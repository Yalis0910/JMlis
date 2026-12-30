import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/i18n/app_i18n.dart';
import '../../core/storage/media_disk_cache.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/repositories/offline_plugin_delegate.dart';
import '../../data/sources/comic_data_source.dart';
import '../../plugins/models/plugin_models.dart';
import '../../plugins/offline/plugin_offline_downloader.dart';
import '../../plugins/providers/plugin_controller.dart';
import '../../plugins/runtime/browser_transport.dart';
import '../../plugins/storage/plugin_library_store.dart';
import '../novel/novel_reader_adapter.dart';
import '../novel/novel_reader_screen.dart';
import '../reader/comic_reader_adapter.dart';
import '../reader/reader_screen.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/liquid_glass.dart';
import 'plugin_browse_screen.dart';
import 'plugin_widgets.dart';
import 'video_player_screen.dart';

class _PluginComicAdapter extends ComicReaderAdapter {
  final PluginController controller;
  final PluginLibraryNotifier libraryNotifier;
  final InstalledPluginRecord plugin;
  final PluginWorkDetail detail;
  final String fallbackCover;
  final List<PluginChapter>? chaptersOverride;
  final Map<String, List<PluginPageImage>> _rawPageMeta = {};
  final Map<String, int> _resolvedScramble = {};

  _PluginComicAdapter({
    required this.controller,
    required this.libraryNotifier,
    required this.plugin,
    required this.detail,
    this.fallbackCover = '',
    this.chaptersOverride,
  });

  List<PluginChapter> get _chapters =>
      (chaptersOverride != null && chaptersOverride!.isNotEmpty)
          ? chaptersOverride!
          : detail.effectiveChapters;

  @override
  Future<List<ComicEpisode>> loadEpisodes() async {
    return _chapters
        .asMap()
        .entries
        .map(
          (e) => ComicEpisode(
            photoId: e.value.id,
            index: e.key + 1,
            name: e.value.title,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<List<ChapterImageItem>> loadChapterImages(String chapterId) async {
    final pages = await controller.fetchChapterPages(
      plugin.key,
      workId: detail.id,
      chapterId: chapterId,
    );
    _rawPageMeta[chapterId] = pages;
    return pages.asMap().entries.map((e) {
      final p = e.value;
      final tokenOrUrl = p.url.isNotEmpty ? p.url : p.token;
      return ChapterImageItem(
        index: e.key + 1,
        url: tokenOrUrl,
        scrambleId: (p.transform?.type == 'unscramble-strips') ? (p.transform?.segments ?? 0) : 0,
      );
    }).toList(growable: false);
  }

  @override
  String diskCacheBucketName() => MediaDiskCache.pluginBucketName(plugin.key);

  @override
  String diskCacheKey(String chapterId, ChapterImageItem item) =>
      'page|${plugin.key}|${detail.id}|$chapterId|${item.index}';

  @override
  int expectedScrambleNum(ChapterImageItem item) => item.scrambleId;

  @override
  int expectedScrambleNumForChapter(String chapterId, ChapterImageItem item) =>
      _resolvedScramble['$chapterId|${item.index}'] ?? item.scrambleId;

  @override
  Future<({Uint8List bytes, int scrambleNum})> fetchImageRaw(
    String chapterId,
    ChapterImageItem item, {
    CancelToken? cancelToken,
    bool foreground = true,
  }) async {
    final list = _rawPageMeta[chapterId] ?? const <PluginPageImage>[];
    final idx = item.index - 1;
    var meta = (idx >= 0 && idx < list.length) ? list[idx] : null;
    if (meta == null || (meta.url.isEmpty && meta.token.isNotEmpty)) {
      meta = await controller.resolveImagePage(
        plugin.key,
        workId: detail.id,
        chapterId: chapterId,
        index: idx,
        token: meta?.token ?? item.url,
        cancelToken: cancelToken,
      );
      if (idx >= 0 && idx < list.length) {
        final updated = List<PluginPageImage>.from(list);
        updated[idx] = meta;
        _rawPageMeta[chapterId] = updated;
      }
    }
    final bridge = await controller.bridgeFor(plugin.key);
    final mergedHeaders = <String, String>{
      ...plugin.manifest.imageHeaders,
      ...meta.headers,
    };
    final res = await controller.imageService.fetchAndCacheImage(
      pluginKey: plugin.key,
      bridge: bridge,
      url: meta.url,
      cacheKey: diskCacheKey(chapterId, item),
      headers: mergedHeaders,
      decrypt: meta.decrypt ?? plugin.manifest.imageDecrypt,
      transform: meta.transform,
      cancelToken: cancelToken,
    );
    _resolvedScramble['$chapterId|${item.index}'] = res.scrambleNum;
    return (bytes: res.bytes, scrambleNum: res.scrambleNum);
  }

  @override
  void onReadingProgress({
    required String chapterId,
    required int pageIndex,
    required int totalPages,
  }) {
    final chapterTitle = _chapters
            .where((c) => c.id == chapterId)
            .firstOrNull
            ?.title ??
        '';
    unawaited(
      libraryNotifier.recordProgress(
        PluginProgressRecord(
          sourceKey: plugin.key,
          workId: detail.id,
          mediaType: PluginMediaType.comic,
          title: detail.title,
          cover: detail.cover.isNotEmpty ? detail.cover : fallbackCover,
          chapterId: chapterId,
          chapterTitle: chapterTitle,
          pageIndex: pageIndex,
          totalPages: totalPages,
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      ),
    );
  }
}

class _PluginNovelAdapter extends NovelReaderAdapter {
  final PluginController controller;
  final PluginLibraryNotifier libraryNotifier;
  final InstalledPluginRecord plugin;
  final PluginWorkDetail detail;
  final String fallbackCover;
  final List<PluginChapter>? chaptersOverride;

  _PluginNovelAdapter({
    required this.controller,
    required this.libraryNotifier,
    required this.plugin,
    required this.detail,
    this.fallbackCover = '',
    this.chaptersOverride,
  });

  List<PluginChapter> get _chapters =>
      (chaptersOverride != null && chaptersOverride!.isNotEmpty)
          ? chaptersOverride!
          : detail.effectiveChapters;

  @override
  Future<List<NovelChapterMetaModel>> loadChapters() async {
    return _chapters
        .asMap()
        .entries
        .map(
          (e) => NovelChapterMetaModel(
            ncid: e.value.id,
            title: e.value.title,
            sort: '${e.key + 1}',
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<NovelChapterContentModel> loadChapter(String chapterId) async {
    final chap = await controller.fetchTextChapter(
      plugin.key,
      workId: detail.id,
      chapterId: chapterId,
    );
    return NovelChapterContentModel(
      ncid: chapterId,
      nid: detail.id,
      title: chap.title.isNotEmpty ? chap.title : detail.title,
      name: chap.title,
      contentText: chap.paragraphs.join('\n\n'),
      paragraphs: chap.paragraphs,
    );
  }

  @override
  void onReadingProgress({
    required String chapterId,
    required int chapterIndex,
    required int totalChapters,
    required double scrollRatio,
  }) {
    final chapterTitle = _chapters
            .where((c) => c.id == chapterId)
            .firstOrNull
            ?.title ??
        '';
    unawaited(
      libraryNotifier.recordProgress(
        PluginProgressRecord(
          sourceKey: plugin.key,
          workId: detail.id,
          mediaType: PluginMediaType.novel,
          title: detail.title,
          cover: detail.cover.isNotEmpty ? detail.cover : fallbackCover,
          chapterId: chapterId,
          chapterTitle: chapterTitle,
          pageIndex: chapterIndex,
          totalPages: totalChapters,
          scrollRatio: scrollRatio,
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      ),
    );
  }
}

class PluginDetailScreen extends ConsumerStatefulWidget {
  final String pluginKey;
  final String workId;
  final PluginWorkItem? preview;

  const PluginDetailScreen({
    super.key,
    required this.pluginKey,
    required this.workId,
    this.preview,
  });

  @override
  ConsumerState<PluginDetailScreen> createState() => _PluginDetailScreenState();
}

class _PluginDetailScreenState extends ConsumerState<PluginDetailScreen> {
  int _detailLoadGen = 0;
  PluginWorkDetail? _detail;
  List<PluginComment> _commentItems = const [];
  int _commentPage = 1;
  bool _commentsHasNext = false;
  bool _commentsLoading = false;
  bool _commentsLoadingMore = false;
  Object? _commentsError;
  final Map<String, List<PluginComment>> _loadedReplies = {};
  final Set<String> _loadingReplyIds = {};
  final Map<String, Object> _replyErrors = {};
  List<PluginWorkItem> _extraRelated = const [];
  int _relatedPage = 1;
  bool _relatedHasNext = false;
  bool _relatedLoading = false;
  bool _relatedLoadingMore = false;
  bool? _originFavorited;
  String? _originFavoriteFolderId;
  bool _originFavBusy = false;
  bool? _originSubscribed;
  bool _originSubBusy = false;
  bool _originActionActive = false;
  String? _actionBanner;
  Timer? _actionBannerTimer;
  bool _downloadBusy = false;
  bool _descriptionExpanded = false;
  bool _loading = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(ref.read(pluginLibraryProvider.notifier).ensureLoaded());
      _load();
    });
  }

  @override
  void dispose() {
    _actionBannerTimer?.cancel();
    super.dispose();
  }

  void _showActionBanner(String message) {
    _actionBannerTimer?.cancel();
    if (!mounted) return;
    setState(() => _actionBanner = message);
    _actionBannerTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _actionBanner = null);
    });
  }

  Uri? _validExternalUri(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) return null;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return null;
    return uri;
  }

  Future<void> _showExternalUrlSheet(PluginWorkDetail d) async {
    final uri = _validExternalUri(d.url);
    if (uri == null) return;
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(
          uri.toString(),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () async {
              Navigator.of(ctx).pop();
              try {
                final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
                if (!ok && mounted) {
                  _showActionBanner('无法打开外部浏览器');
                }
              } catch (_) {
                if (mounted) _showActionBanner('打开原网页失败');
              }
            },
            child: const Text('在浏览器中打开原网页'),
          ),
          CupertinoActionSheetAction(
            onPressed: () async {
              Navigator.of(ctx).pop();
              await Clipboard.setData(ClipboardData(text: uri.toString()));
              unawaited(HapticFeedback.lightImpact());
              _showActionBanner('已复制链接');
            },
            child: const Text('复制原站链接'),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('取消'),
        ),
      ),
    );
  }

  Future<void> _load() async {
    final gen = ++_detailLoadGen;
    setState(() {
      _loading = true;
      _error = null;
      _commentItems = const [];
      _commentPage = 1;
      _commentsHasNext = false;
      _commentsLoading = false;
      _commentsLoadingMore = false;
      _commentsError = null;
      _loadedReplies.clear();
      _loadingReplyIds.clear();
      _replyErrors.clear();
      _extraRelated = const [];
      _relatedPage = 1;
      _relatedHasNext = false;
      _relatedLoading = false;
      _relatedLoadingMore = false;
      _descriptionExpanded = false;
    });
    final ctrl = ref.read(pluginControllerProvider.notifier);
    final plugin = ctrl.pluginByKey(widget.pluginKey);
    try {
      final detail = await ctrl.fetchDetail(widget.pluginKey, widget.workId);
      if (!mounted || gen != _detailLoadGen) return;
      final shouldLoadComments = plugin?.manifest.capabilities.comments == true;
      final shouldLoadRelated =
          detail.related.isEmpty && plugin?.manifest.capabilities.related == true;
      setState(() {
        _detail = detail;
        _originFavorited = detail.isFavorited;
        _originFavoriteFolderId = detail.favoriteFolderId;
        _originSubscribed = detail.isSubscribed;
        _loading = false;
      });
      if (shouldLoadRelated) {
        unawaited(_loadRelated(gen: gen, loadMore: false));
      }
      if (shouldLoadComments) {
        unawaited(_loadComments(gen: gen, loadMore: false));
      }
    } catch (e) {
      if (!mounted || gen != _detailLoadGen) return;
      setState(() {
        _error = e;
        _loading = false;
        _commentsLoading = false;
        _relatedLoading = false;
      });
    }
  }

  Future<void> _loadRelated({int? gen, required bool loadMore}) async {
    final activeGen = gen ?? _detailLoadGen;
    if (loadMore && (_relatedLoadingMore || !_relatedHasNext)) return;
    final nextPage = loadMore ? _relatedPage + 1 : 1;
    setState(() {
      if (loadMore) {
        _relatedLoadingMore = true;
      } else {
        _relatedLoading = true;
      }
    });
    try {
      final res = await ref.read(pluginControllerProvider.notifier).fetchRelated(
            widget.pluginKey,
            widget.workId,
            page: nextPage,
          );
      if (!mounted || activeGen != _detailLoadGen) return;
      setState(() {
        if (loadMore) {
          final seen = _extraRelated.map((e) => e.id).toSet();
          final merged = List<PluginWorkItem>.from(_extraRelated);
          for (final item in res.items) {
            if (item.id == widget.workId || seen.contains(item.id)) continue;
            seen.add(item.id);
            merged.add(item);
          }
          _extraRelated = merged;
        } else {
          _extraRelated = res.items
              .where((item) => item.id != widget.workId)
              .toList(growable: false);
        }
        _relatedPage = res.page > 0 ? res.page : nextPage;
        _relatedHasNext = res.hasNext;
        _relatedLoading = false;
        _relatedLoadingMore = false;
      });
    } catch (_) {
      if (!mounted || activeGen != _detailLoadGen) return;
      setState(() {
        _relatedLoading = false;
        _relatedLoadingMore = false;
      });
    }
  }

  Future<void> _loadComments({int? gen, required bool loadMore}) async {
    final activeGen = gen ?? _detailLoadGen;
    if (loadMore && (_commentsLoadingMore || !_commentsHasNext)) return;
    final nextPage = loadMore ? _commentPage + 1 : 1;
    setState(() {
      if (loadMore) {
        _commentsLoadingMore = true;
      } else {
        _commentsLoading = true;
        _commentsError = null;
      }
    });
    try {
      final comments = await ref.read(pluginControllerProvider.notifier).fetchComments(
            widget.pluginKey,
            widget.workId,
            page: nextPage,
          );
      if (!mounted || activeGen != _detailLoadGen) return;
      setState(() {
        if (loadMore) {
          final seen = _commentItems
              .where((e) => e.id.isNotEmpty)
              .map((e) => e.id)
              .toSet();
          final merged = List<PluginComment>.from(_commentItems);
          for (final c in comments.items) {
            if (c.id.isNotEmpty && !seen.add(c.id)) continue;
            merged.add(c);
          }
          _commentItems = merged;
        } else {
          _commentItems = comments.items;
        }
        _commentPage = nextPage;
        _commentsHasNext = comments.hasNext;
        _commentsLoading = false;
        _commentsLoadingMore = false;
        _commentsError = null;
      });
    } catch (e) {
      if (!mounted || activeGen != _detailLoadGen) return;
      setState(() {
        _commentsLoading = false;
        _commentsLoadingMore = false;
        if (!loadMore) {
          _commentsError = e;
        } else {
          _showActionBanner('加载更多评论失败，请重试');
        }
      });
    }
  }

  Future<void> _loadReplies(String commentId) async {
    final activeGen = _detailLoadGen;
    if (_loadingReplyIds.contains(commentId) || _loadedReplies.containsKey(commentId)) {
      return;
    }
    setState(() {
      _loadingReplyIds.add(commentId);
      _replyErrors.remove(commentId);
    });
    try {
      final page = await ref.read(pluginControllerProvider.notifier).fetchComments(
            widget.pluginKey,
            widget.workId,
            parentId: commentId,
          );
      if (!mounted || activeGen != _detailLoadGen) return;
      setState(() {
        _loadedReplies[commentId] = page.items;
        _loadingReplyIds.remove(commentId);
        _replyErrors.remove(commentId);
      });
    } catch (e) {
      if (!mounted || activeGen != _detailLoadGen) return;
      setState(() {
        _loadingReplyIds.remove(commentId);
        _replyErrors[commentId] = e;
      });
    }
  }

  String _cleanCommentBody(String raw) {
    return raw
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll('\r\n', '\n')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  void _openAuthorSearch(InstalledPluginRecord plugin, PluginWorkDetail d, String author) {
    final useTarget = d.authors.length == 1 && d.authorSearch != null;
    final keyword = (useTarget && d.authorSearch!.keyword.isNotEmpty)
        ? d.authorSearch!.keyword
        : author;
    final filters = (useTarget && d.authorSearch!.filters.isNotEmpty)
        ? d.authorSearch!.filters
        : (d.authorSearch?.filters.isNotEmpty == true ? d.authorSearch!.filters : null);
    Navigator.of(context).push(
      CupertinoPageRoute(
        builder: (_) => PluginBrowseScreen(
          pluginKey: plugin.key,
          initialQuery: keyword,
          initialFilters: filters,
        ),
      ),
    );
  }

  Widget _buildCommentItem(
    BuildContext context,
    AppI18n i18n,
    PluginComment c, {
    int depth = 0,
  }) {
    final isReply = depth > 0;
    final inlineReplies = c.replies;
    final fetchedReplies = _loadedReplies[c.id];
    final replies = fetchedReplies ?? inlineReplies;
    final isLoadingReply = _loadingReplyIds.contains(c.id);
    final hasReplyError = _replyErrors.containsKey(c.id);
    final canFetchReplies = depth < 4 &&
        c.id.trim().isNotEmpty &&
        c.repliesAvailable &&
        c.replyCount > 0 &&
        fetchedReplies == null &&
        inlineReplies.isEmpty;
    final avatarSize = isReply ? 22.0 : 26.0;

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (c.authorAvatar.isNotEmpty) ...[
              PluginCoverImage(
                pluginKey: widget.pluginKey,
                url: c.authorAvatar,
                width: avatarSize,
                height: avatarSize,
                borderRadius: 999,
                fallbackIcon: CupertinoIcons.person_circle,
                allowPreview: false,
              ),
              const SizedBox(width: 7),
            ],
            Expanded(
              child: Text(
                c.authorName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: isReply ? 12 : 13,
                  fontWeight: FontWeight.w600,
                  color: LiquidTokens.ink(context),
                ),
              ),
            ),
            if (c.likes > 0) ...[
              Icon(
                CupertinoIcons.hand_thumbsup,
                size: 11.5,
                color: LiquidTokens.muted(context),
              ),
              const SizedBox(width: 3),
              Text(
                '${c.likes}',
                style: TextStyle(fontSize: 11, color: LiquidTokens.muted(context)),
              ),
              const SizedBox(width: 8),
            ],
            if (c.date.isNotEmpty)
              Text(
                c.date,
                style: TextStyle(fontSize: 11, color: LiquidTokens.muted(context)),
              ),
          ],
        ),
        const SizedBox(height: 5),
        Text(
          i18n.td(_cleanCommentBody(c.body)),
          style: TextStyle(
            fontSize: isReply ? 12.5 : 13,
            height: 1.45,
            color: LiquidTokens.ink(context),
          ),
        ),
        if (canFetchReplies) ...[
          const SizedBox(height: 6),
          CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            minimumSize: Size.zero,
            color: hasReplyError
                ? LiquidTokens.elevated(context)
                : LiquidTokens.accentSoft(context),
            borderRadius: BorderRadius.circular(999),
            onPressed: isLoadingReply ? null : () => unawaited(_loadReplies(c.id)),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isLoadingReply) ...[
                  const CupertinoActivityIndicator(radius: 6),
                  const SizedBox(width: 5),
                ],
                Text(
                  isLoadingReply
                      ? '加载回复中…'
                      : (hasReplyError ? '回复加载失败 · 重试' : '查看 ${c.replyCount} 条回复'),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: hasReplyError
                        ? LiquidTokens.ink(context)
                        : LiquidTokens.accentStrong(context),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (replies.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.only(left: 10),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(color: LiquidTokens.separator(context), width: 1.5),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < replies.length; i++) ...[
                  _buildCommentItem(context, i18n, replies[i], depth: depth + 1),
                  if (i < replies.length - 1) const SizedBox(height: 8),
                ],
              ],
            ),
          ),
        ],
      ],
    );

    if (isReply) return content;
    return LiquidSolidCard(
      padding: const EdgeInsets.all(12),
      child: content,
    );
  }

  Future<void> _showLoginRequiredDialog(
    InstalledPluginRecord plugin,
    String message,
  ) async {
    await showCupertinoDialog<void>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('需要登录站点账号'),
        content: Text(message.isNotEmpty ? message : '请先登录该插件源站点后再操作原站收藏'),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () async {
              Navigator.of(ctx).pop();
              await showPluginAccountSheet(context, ref, plugin);
              if (mounted) unawaited(_load());
            },
            child: const Text('去登录'),
          ),
        ],
      ),
    );
  }

  Future<void> _showErrorDialog(String title, String message) async {
    await showCupertinoDialog<void>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleOriginFavorite(
    InstalledPluginRecord plugin,
    PluginWorkDetail d,
  ) async {
    if (_originActionActive) return;
    final ctrl = ref.read(pluginControllerProvider.notifier);
    final nextVal = !(_originFavorited == true);
    _originActionActive = true;
    setState(() => _originFavBusy = true);
    try {
      String? chosenFolder;
      if (nextVal && plugin.manifest.capabilities.favoriteFolders) {
        List<PluginFavoriteFolder> folders = const [];
        try {
          folders = await ctrl.fetchFavoriteFolders(plugin.key);
        } on PluginException catch (e) {
          if (e.code != PluginErrorCode.unsupported) rethrow;
        }
        if (!mounted) return;
        if (folders.length > 1) {
          setState(() => _originFavBusy = false);
          final picked = await showCupertinoModalPopup<String>(
            context: context,
            builder: (ctx) => CupertinoActionSheet(
              title: const Text('选择原站收藏夹'),
              actions: [
                for (final f in folders)
                  CupertinoActionSheetAction(
                    onPressed: () => Navigator.of(ctx).pop(f.id),
                    child: Text(f.count != null ? '${f.name} (${f.count})' : f.name),
                  ),
              ],
              cancelButton: CupertinoActionSheetAction(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('取消'),
              ),
            ),
          );
          if (picked == null || !mounted) return;
          chosenFolder = picked;
          setState(() => _originFavBusy = true);
        } else if (folders.length == 1) {
          chosenFolder = folders.first.id;
        }
      }
      final res = await ctrl.invokeInteraction(
        plugin.key,
        workId: d.id,
        type: 'favorite',
        value: nextVal,
        folder: nextVal ? chosenFolder : _originFavoriteFolderId,
      );
      if (!mounted) return;
      if (!res.ok) {
        setState(() => _originFavBusy = false);
        await _showErrorDialog(
          '原站收藏操作失败',
          res.message.isNotEmpty ? res.message : '原站收藏操作未成功',
        );
      } else {
        final resolvedFav = res.favorited ?? nextVal;
        setState(() {
          _originFavorited = resolvedFav;
          if (resolvedFav) {
            if (chosenFolder != null && chosenFolder.isNotEmpty) {
              _originFavoriteFolderId = chosenFolder;
            }
          } else {
            _originFavoriteFolderId = null;
          }
        });
      }
    } on PluginException catch (e) {
      if (!mounted) return;
      setState(() => _originFavBusy = false);
      if (e.code == PluginErrorCode.loginRequired) {
        await _showLoginRequiredDialog(plugin, e.message);
      } else {
        await _showErrorDialog(
          '原站收藏操作失败',
          e.message.isNotEmpty ? e.message : e.toString(),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _originFavBusy = false);
      await _showErrorDialog(
        '原站收藏操作失败',
        '$e'.replaceFirst('Exception: ', ''),
      );
    } finally {
      _originActionActive = false;
      if (mounted) setState(() => _originFavBusy = false);
    }
  }

  Future<void> _manageOriginFolders(
    InstalledPluginRecord plugin,
    PluginWorkDetail d,
  ) async {
    if (_originActionActive) return;
    final ctrl = ref.read(pluginControllerProvider.notifier);
    _originActionActive = true;
    setState(() => _originFavBusy = true);
    try {
      final folders = await ctrl.fetchFavoriteFolders(plugin.key);
      if (!mounted) return;
      setState(() => _originFavBusy = false);
      if (folders.isEmpty) {
        _showActionBanner('暂无可用的原站收藏夹');
        return;
      }
      final picked = await showCupertinoModalPopup<PluginFavoriteFolder>(
        context: context,
        builder: (ctx) => CupertinoActionSheet(
          title: const Text('管理原站收藏夹'),
          actions: [
            for (final f in folders)
              CupertinoActionSheetAction(
                onPressed: () => Navigator.of(ctx).pop(f),
                child: Text(f.count != null ? '${f.name} (${f.count})' : f.name),
              ),
          ],
          cancelButton: CupertinoActionSheetAction(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
        ),
      );
      if (picked == null || !mounted) return;
      final add = await showCupertinoModalPopup<bool>(
        context: context,
        builder: (ctx) => CupertinoActionSheet(
          title: Text(picked.name),
          actions: [
            CupertinoActionSheetAction(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text('加入「${picked.name}」'),
            ),
            CupertinoActionSheetAction(
              isDestructiveAction: true,
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text('移出「${picked.name}」'),
            ),
          ],
          cancelButton: CupertinoActionSheetAction(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
        ),
      );
      if (add == null || !mounted) return;
      setState(() => _originFavBusy = true);
      final res = await ctrl.invokeInteraction(
        plugin.key,
        workId: d.id,
        type: 'favorite',
        value: add,
        folder: picked.id,
      );
      if (!mounted) return;
      if (!res.ok) {
        setState(() => _originFavBusy = false);
        await _showErrorDialog(
          '收藏夹操作失败',
          res.message.isNotEmpty ? res.message : '操作未成功',
        );
      } else {
        setState(() {
          if (res.favorited != null) {
            _originFavorited = res.favorited!;
          } else if (picked.id == 'LL' || picked.id.isEmpty) {
            _originFavorited = add;
          }
          if (add && picked.id.isNotEmpty) {
            _originFavoriteFolderId = picked.id;
          } else if (!add && _originFavoriteFolderId == picked.id) {
            _originFavoriteFolderId = null;
          }
        });
        _showActionBanner(add ? '已加入「${picked.name}」' : '已移出「${picked.name}」');
      }
    } on PluginException catch (e) {
      if (!mounted) return;
      setState(() => _originFavBusy = false);
      if (e.code == PluginErrorCode.loginRequired) {
        await _showLoginRequiredDialog(plugin, e.message);
      } else {
        await _showErrorDialog(
          '收藏夹操作失败',
          e.message.isNotEmpty ? e.message : e.toString(),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _originFavBusy = false);
      await _showErrorDialog(
        '收藏夹操作失败',
        '$e'.replaceFirst('Exception: ', ''),
      );
    } finally {
      _originActionActive = false;
      if (mounted) setState(() => _originFavBusy = false);
    }
  }

  Future<void> _toggleOriginSubscribe(
    InstalledPluginRecord plugin,
    PluginWorkDetail d,
  ) async {
    if (_originActionActive) return;
    final ctrl = ref.read(pluginControllerProvider.notifier);
    final nextVal = !(_originSubscribed == true);
    _originActionActive = true;
    setState(() => _originSubBusy = true);
    try {
      final res = await ctrl.invokeInteraction(
        plugin.key,
        workId: d.id,
        type: 'subscribe',
        value: nextVal,
      );
      if (!mounted) return;
      if (!res.ok) {
        setState(() => _originSubBusy = false);
        await _showErrorDialog(
          '订阅操作失败',
          res.message.isNotEmpty ? res.message : '订阅操作未成功',
        );
      } else {
        final resolved = res.subscribed ?? res.favorited ?? nextVal;
        setState(() => _originSubscribed = resolved);
        _showActionBanner(resolved ? '已订阅作者' : '已取消订阅');
      }
    } on PluginException catch (e) {
      if (!mounted) return;
      setState(() => _originSubBusy = false);
      if (e.code == PluginErrorCode.loginRequired) {
        await _showLoginRequiredDialog(plugin, e.message);
      } else {
        await _showErrorDialog(
          '订阅操作失败',
          e.message.isNotEmpty ? e.message : e.toString(),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _originSubBusy = false);
      await _showErrorDialog(
        '订阅操作失败',
        '$e'.replaceFirst('Exception: ', ''),
      );
    } finally {
      _originActionActive = false;
      if (mounted) setState(() => _originSubBusy = false);
    }
  }

  Future<String?> _pickOfflineFolderOptional() async {
    final folders = ref.read(hybridControllerProvider).offlineFolders;
    if (folders.isEmpty) return '';
    return showCupertinoModalPopup<String>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: const Text('选择离线文件夹'),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () => Navigator.of(ctx).pop(''),
            child: const Text('未分类'),
          ),
          for (final f in folders)
            CupertinoActionSheetAction(
              onPressed: () => Navigator.of(ctx).pop(f.folderId),
              child: Text(f.name),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('取消'),
        ),
      ),
    );
  }

  ({String coverUrl, List<String> fallbackUrls}) _resolveDownloadCover(
    InstalledPluginRecord plugin,
    PluginWorkDetail d,
    PluginController pluginCtrl,
  ) {
    final detailCover = d.cover.trim();
    final previewCover = (widget.preview?.cover ?? '').trim();
    if (detailCover.isEmpty) {
      return (coverUrl: previewCover, fallbackUrls: const []);
    }
    if (previewCover.isEmpty || previewCover == detailCover) {
      return (coverUrl: detailCover, fallbackUrls: const []);
    }
    final detailCached = pluginCtrl.peekCachedCoverSync(
      pluginKey: plugin.key,
      coverUrl: detailCover,
    );
    final previewCached = pluginCtrl.peekCachedCoverSync(
      pluginKey: plugin.key,
      coverUrl: previewCover,
    );
    if (detailCached == null && previewCached != null) {
      return (coverUrl: previewCover, fallbackUrls: <String>[detailCover]);
    }
    return (coverUrl: detailCover, fallbackUrls: <String>[previewCover]);
  }

  Future<void> _handleDownloadTap(
    InstalledPluginRecord plugin,
    PluginWorkDetail d,
  ) async {
    if (_downloadBusy) return;
    final hybridCtrl = ref.read(hybridControllerProvider.notifier);
    final pluginCtrl = ref.read(pluginControllerProvider.notifier);
    hybridCtrl.attachPluginDownloadDelegate(PluginOfflineDownloader(pluginCtrl));
    final workMediaType = resolvePluginWorkMediaType(
      manifest: plugin.manifest,
      detail: d,
      preview: widget.preview,
    );
    final allChapters = d.effectiveChapters;
    if (allChapters.isEmpty) {
      _showActionBanner('暂无可下载章节');
      return;
    }
    final typedChapters = allChapters
        .where(
          (c) =>
              resolvePluginWorkMediaType(
                manifest: plugin.manifest,
                detail: d,
                preview: widget.preview,
                chapter: c,
              ) ==
              workMediaType,
        )
        .toList(growable: false);
    final effectiveDownloadType = typedChapters.isNotEmpty
        ? workMediaType
        : resolvePluginWorkMediaType(
            manifest: plugin.manifest,
            detail: d,
            preview: widget.preview,
            chapter: allChapters.first,
          );
    final effectiveTypedChapters = typedChapters.isNotEmpty
        ? typedChapters
        : allChapters
            .where(
              (c) =>
                  resolvePluginWorkMediaType(
                    manifest: plugin.manifest,
                    detail: d,
                    preview: widget.preview,
                    chapter: c,
                  ) ==
                  effectiveDownloadType,
            )
            .toList(growable: false);
    final chapters = effectiveTypedChapters.isNotEmpty ? effectiveTypedChapters : allChapters;
    final resolvedCover = _resolveDownloadCover(plugin, d, pluginCtrl);
    final coverUrl = resolvedCover.coverUrl;
    final coverFallbackUrls = resolvedCover.fallbackUrls;
    final author = d.authors.join(', ');

    if (effectiveDownloadType == PluginMediaType.comic) {
      List<({String id, String title, int index})> chosenChapters;
      if (chapters.length == 1) {
        chosenChapters = [(id: chapters.first.id, title: chapters.first.title, index: 1)];
      } else {
        final pick = await showCupertinoModalPopup<String>(
          context: context,
          builder: (ctx) => CupertinoActionSheet(
            title: Text('下载漫画 · ${chapters.length} 话'),
            actions: [
              CupertinoActionSheetAction(
                isDefaultAction: true,
                onPressed: () => Navigator.of(ctx).pop('__ALL__'),
                child: Text('下载全部 (${chapters.length} 话)'),
              ),
              for (var i = 0; i < chapters.length && i < 12; i++)
                CupertinoActionSheetAction(
                  onPressed: () => Navigator.of(ctx).pop(chapters[i].id),
                  child: Text(chapters[i].title.isNotEmpty ? chapters[i].title : '第 ${i + 1} 话'),
                ),
            ],
            cancelButton: CupertinoActionSheetAction(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消'),
            ),
          ),
        );
        if (pick == null || !mounted) return;
        if (pick == '__ALL__') {
          chosenChapters = [
            for (var i = 0; i < chapters.length; i++)
              (id: chapters[i].id, title: chapters[i].title, index: i + 1),
          ];
        } else {
          final idx = chapters.indexWhere((c) => c.id == pick);
          final ch = idx >= 0 ? chapters[idx] : chapters.first;
          chosenChapters = [(id: ch.id, title: ch.title, index: idx >= 0 ? idx + 1 : 1)];
        }
      }
      final folderId = await _pickOfflineFolderOptional();
      if (folderId == null || !mounted) return;
      setState(() => _downloadBusy = true);
      try {
        final added = await hybridCtrl.enqueuePluginComicOffline(
          pluginKey: plugin.key,
          workId: d.id,
          title: d.title,
          author: author,
          coverUrl: coverUrl,
          coverFallbackUrls: coverFallbackUrls,
          coverAspect: d.coverAspect,
          chapters: chosenChapters,
          folderId: folderId.isEmpty ? null : folderId,
        );
        if (mounted) {
          _showActionBanner(added > 0 ? '已加入本地书架下载队列' : '已在下载队列中');
        }
      } finally {
        if (mounted) setState(() => _downloadBusy = false);
      }
      return;
    }

    if (effectiveDownloadType == PluginMediaType.novel) {
      List<OfflineNovelChapterSpec> specs = [
        for (var i = 0; i < chapters.length; i++)
          OfflineNovelChapterSpec(
            chapterId: chapters[i].id,
            title: chapters[i].title.isNotEmpty ? chapters[i].title : '第 ${i + 1} 章',
          ),
      ];
      if (specs.length > 50) {
        final pick = await showCupertinoModalPopup<String>(
          context: context,
          builder: (ctx) => CupertinoActionSheet(
            title: Text('下载小说 · 共 ${specs.length} 章'),
            actions: [
              CupertinoActionSheetAction(
                isDefaultAction: true,
                onPressed: () => Navigator.of(ctx).pop('all'),
                child: Text('下载全本 (${specs.length} 章)'),
              ),
              CupertinoActionSheetAction(
                onPressed: () => Navigator.of(ctx).pop('first50'),
                child: const Text('先下载前 50 章'),
              ),
            ],
            cancelButton: CupertinoActionSheetAction(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消'),
            ),
          ),
        );
        if (pick == null || !mounted) return;
        if (pick == 'first50') specs = specs.take(50).toList(growable: false);
      }
      final folderId = await _pickOfflineFolderOptional();
      if (folderId == null || !mounted) return;
      setState(() => _downloadBusy = true);
      try {
        final added = await hybridCtrl.enqueuePluginNovelOffline(
          pluginKey: plugin.key,
          workId: d.id,
          title: d.title,
          author: author,
          coverUrl: coverUrl,
          coverFallbackUrls: coverFallbackUrls,
          chapters: specs,
          folderId: folderId.isEmpty ? null : folderId,
        );
        if (mounted) {
          _showActionBanner(added > 0 ? '已加入本地书架下载队列' : '已在下载队列中');
        }
      } finally {
        if (mounted) setState(() => _downloadBusy = false);
      }
      return;
    }

    // Video plugin download (MP4 only in Phase A; HLS slot reserved).
    if (plugin.manifest.capabilities.webVideo && !plugin.manifest.capabilities.videos) {
      await _showErrorDialog('暂不支持离线下载', '该视频源仅支持网页流式播放，暂不支持离线下载。');
      return;
    }
    var epIdx = 0;
    if (chapters.length > 1) {
      final pickedEp = await showCupertinoModalPopup<int>(
        context: context,
        builder: (ctx) => CupertinoActionSheet(
          title: Text('选择要下载的分集 (${chapters.length} 集)'),
          actions: [
            for (var i = 0; i < chapters.length && i < 20; i++)
              CupertinoActionSheetAction(
                onPressed: () => Navigator.of(ctx).pop(i),
                child: Text(chapters[i].title.isNotEmpty ? chapters[i].title : '第 ${i + 1} 集'),
              ),
          ],
          cancelButton: CupertinoActionSheetAction(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
        ),
      );
      if (pickedEp == null || !mounted) return;
      epIdx = pickedEp;
    }
    setState(() => _downloadBusy = true);
    try {
      final ep = chapters[epIdx];
      final sources = await pluginCtrl.fetchVideoSources(
        plugin.key,
        workId: d.id,
        episodeId: ep.id,
      );
      if (!mounted) return;
      final mp4Sources = sources.where((s) {
        final fmt = s.format.toLowerCase();
        final lowerUrl = s.url.split('?').first.toLowerCase();
        return fmt == 'mp4' && !lowerUrl.endsWith('.m3u8');
      }).toList(growable: false);
      setState(() => _downloadBusy = false);
      if (mp4Sources.isEmpty) {
        await _showErrorDialog('暂不支持离线下载', '该视频源仅支持流式播放（如 HLS），暂不支持离线下载。');
        return;
      }
      final chosen = await showCupertinoModalPopup<PluginVideoSource>(
        context: context,
        builder: (ctx) => CupertinoActionSheet(
          title: const Text('选择下载清晰度'),
          actions: [
            for (final s in mp4Sources)
              CupertinoActionSheetAction(
                isDefaultAction: s.preferred,
                onPressed: () => Navigator.of(ctx).pop(s),
                child: Text(
                  '${s.label.isNotEmpty ? s.label : '${s.quality}P'}${s.preferred ? '（默认）' : ''}',
                ),
              ),
          ],
          cancelButton: CupertinoActionSheetAction(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
        ),
      );
      if (chosen == null || !mounted) return;
      final folderId = await _pickOfflineFolderOptional();
      if (folderId == null || !mounted) return;
      final added = await hybridCtrl.enqueuePluginVideoOffline(
        pluginKey: plugin.key,
        workId: d.id,
        title: d.title,
        author: author,
        coverUrl: coverUrl,
        coverFallbackUrls: coverFallbackUrls,
        coverAspect: d.coverAspect ?? (16 / 9),
        durationText: widget.preview?.duration ?? '',
        episodeId: ep.id,
        episodeTitle: ep.title,
        episodeIndex: epIdx + 1,
        preferredQuality: chosen.quality,
        folderId: folderId.isEmpty ? null : folderId,
      );
      if (mounted) {
        _showActionBanner(added > 0 ? '已加入本地书架下载队列' : '已在下载队列中');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _downloadBusy = false);
        await _showErrorDialog('解析下载源失败', '$e'.replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _downloadBusy = false);
    }
  }

  void _openChapter(InstalledPluginRecord plugin, PluginWorkDetail detail, PluginChapter chapter) {
    final ctrl = ref.read(pluginControllerProvider.notifier);
    final libNotifier = ref.read(pluginLibraryProvider.notifier);
    final saved = ref.read(pluginLibraryProvider).progressFor(plugin.key, detail.id);
    final fallbackCover = widget.preview?.cover ?? '';
    final effectiveCover = detail.cover.isNotEmpty ? detail.cover : fallbackCover;
    final chapterMediaType = resolvePluginWorkMediaType(
      manifest: plugin.manifest,
      detail: detail,
      preview: widget.preview,
      chapter: chapter,
    );
    final allChapters = detail.effectiveChapters;
    final sameTypeChapters = allChapters
        .where(
          (c) =>
              resolvePluginWorkMediaType(
                manifest: plugin.manifest,
                detail: detail,
                preview: widget.preview,
                chapter: c,
              ) ==
              chapterMediaType,
        )
        .toList(growable: false);
    final scopedChapters = sameTypeChapters.isNotEmpty ? sameTypeChapters : [chapter];
    if (chapterMediaType == PluginMediaType.comic) {
      final adapter = _PluginComicAdapter(
        controller: ctrl,
        libraryNotifier: libNotifier,
        plugin: plugin,
        detail: detail,
        fallbackCover: fallbackCover,
        chaptersOverride: scopedChapters,
      );
      final episodes = scopedChapters
          .asMap()
          .entries
          .map((e) => ComicEpisode(photoId: e.value.id, index: e.key + 1, name: e.value.title))
          .toList(growable: false);
      final initPage = (saved != null && saved.chapterId == chapter.id) ? saved.pageIndex : 0;
      Navigator.of(context, rootNavigator: true).push(
        CupertinoPageRoute(
          builder: (_) => ReaderScreen(
            albumId: '${plugin.key}::${detail.id}',
            photoId: chapter.id,
            title: detail.title,
            coverUrl: effectiveCover,
            initialPage: initPage,
            initialEpisodes: episodes,
            adapter: adapter,
          ),
        ),
      );
      return;
    }
    if (chapterMediaType == PluginMediaType.novel) {
      final adapter = _PluginNovelAdapter(
        controller: ctrl,
        libraryNotifier: libNotifier,
        plugin: plugin,
        detail: detail,
        fallbackCover: fallbackCover,
        chaptersOverride: scopedChapters,
      );
      final chapters = scopedChapters
          .asMap()
          .entries
          .map((e) => NovelChapterMetaModel(ncid: e.value.id, title: e.value.title, sort: '${e.key + 1}'))
          .toList(growable: false);
      Navigator.of(context, rootNavigator: true).push(
        CupertinoPageRoute(
          builder: (_) => NovelReaderScreen(
            novelId: '${plugin.key}::${detail.id}',
            chapterId: chapter.id,
            novelTitle: detail.title,
            chapters: chapters,
            coverUrl: effectiveCover,
            author: detail.authors.join(', '),
            initialScrollRatio:
                (saved != null && saved.chapterId == chapter.id) ? saved.scrollRatio : 0.0,
            adapter: adapter,
          ),
        ),
      );
      return;
    }
    if (plugin.manifest.capabilities.webVideo && !plugin.manifest.capabilities.videos) {
      unawaited(() async {
        try {
          final web = await ctrl.fetchWebVideo(
            plugin.key,
            workId: detail.id,
            episodeId: chapter.id,
          );
          if (!mounted || web == null) return;
          await Navigator.of(context, rootNavigator: true).push(
            CupertinoPageRoute(
              builder: (_) => WebVideoFallbackScreen(
                title: detail.title,
                url: web.url,
                navigationDomains: web.navigationDomains,
                pluginKey: plugin.key,
              ),
            ),
          );
        } catch (e) {
          if (!mounted) return;
          showCupertinoDialog<void>(
            context: context,
            builder: (ctx) => CupertinoAlertDialog(
              title: const Text('打开视频失败'),
              content: Text('$e'),
              actions: [
                CupertinoDialogAction(
                  child: const Text('确定'),
                  onPressed: () => Navigator.of(ctx).pop(),
                ),
              ],
            ),
          );
        }
      }());
      return;
    }
    final initPos = (saved != null && saved.chapterId == chapter.id) ? saved.positionSeconds : 0;
    Navigator.of(context, rootNavigator: true).push(
      CupertinoPageRoute(
        builder: (_) => VideoPlayerScreen(
          pluginKey: plugin.key,
          workId: detail.id,
          episodeId: chapter.id,
          title: detail.title,
          coverUrl: effectiveCover,
          initialPositionSeconds: initPos,
          episodes: scopedChapters,
          isLive: plugin.manifest.category.trim().toLowerCase() == 'live',
        ),
      ),
    );
  }

  IconData _mixedChapterIcon(PluginMediaType type) => switch (type) {
        PluginMediaType.comic => CupertinoIcons.photo_on_rectangle,
        PluginMediaType.novel => CupertinoIcons.doc_text,
        PluginMediaType.video => CupertinoIcons.play_rectangle_fill,
        PluginMediaType.mixed => CupertinoIcons.square_grid_2x2,
      };

  String _formatMixedChapterSummary({
    required PluginManifest manifest,
    required PluginWorkDetail detail,
    required List<PluginChapter> chapters,
  }) {
    final counts = <PluginMediaType, int>{};
    for (final c in chapters) {
      final t = resolvePluginWorkMediaType(
        manifest: manifest,
        detail: detail,
        preview: widget.preview,
        chapter: c,
      );
      counts[t] = (counts[t] ?? 0) + 1;
    }
    String labelFor(PluginMediaType t) => switch (t) {
          PluginMediaType.comic => '图集',
          PluginMediaType.novel => '文章',
          PluginMediaType.video => '视频',
          PluginMediaType.mixed => '综合',
        };
    final parts = [
      for (final t in const [
        PluginMediaType.comic,
        PluginMediaType.video,
        PluginMediaType.novel,
        PluginMediaType.mixed,
      ])
        if ((counts[t] ?? 0) > 0) '${labelFor(t)} ×${counts[t]}',
    ];
    return '含 ${parts.join(' · ')}';
  }

  Widget _buildDescriptionCard(
    BuildContext context, {
    required AppI18n i18n,
    required String rawDescription,
    required bool isArticle,
  }) {
    final text = i18n.td(rawDescription).trim();
    final isStructured = text.contains('\n') || text.length >= 140;
    if (!isStructured) {
      return LiquidSolidCard(
        padding: const EdgeInsets.all(14),
        child: Text(
          text,
          style: TextStyle(fontSize: 13.5, height: 1.55, color: LiquidTokens.ink(context)),
        ),
      );
    }

    const previewLimit = 600;
    final rawParagraphs = text
        .split(RegExp(r'\n+'))
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList(growable: false);
    final clipped = <String>[];
    var canCollapse = false;
    var totalLen = 0;
    for (final p in rawParagraphs) {
      final remaining = previewLimit - totalLen;
      if (remaining <= 0) {
        canCollapse = true;
        if (clipped.isNotEmpty) {
          clipped[clipped.length - 1] = '${clipped.last}…';
        }
        break;
      }
      final chars = p.characters;
      final pLen = chars.length;
      if (pLen <= remaining) {
        clipped.add(p);
        totalLen += pLen;
      } else {
        canCollapse = true;
        if (clipped.isEmpty) {
          clipped.add('${chars.take(previewLimit).toString().trimRight()}…');
        } else {
          clipped[clipped.length - 1] = '${clipped.last}…';
        }
        break;
      }
    }
    final displayParagraphs =
        (canCollapse && !_descriptionExpanded) ? clipped : rawParagraphs;

    return LiquidSolidCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            isArticle ? '正文内容' : '简介',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: LiquidTokens.muted(context),
            ),
          ),
          const SizedBox(height: 8),
          SelectableRegion(
            selectionControls: cupertinoTextSelectionHandleControls,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < displayParagraphs.length; i++) ...[
                  if (i > 0) const SizedBox(height: 10),
                  Text(
                    displayParagraphs[i],
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.6,
                      color: LiquidTokens.ink(context),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (canCollapse) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: CupertinoButton(
                key: const ValueKey('plugin_detail_description_toggle'),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                minimumSize: Size.zero,
                color: LiquidTokens.accentSoft(context),
                borderRadius: BorderRadius.circular(999),
                onPressed: () =>
                    setState(() => _descriptionExpanded = !_descriptionExpanded),
                child: Text(
                  _descriptionExpanded ? '收起' : '展开全文',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: LiquidTokens.accentStrong(context),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSecondaryActionButton(
    BuildContext context, {
    required IconData icon,
    required String label,
    required bool active,
    required bool busy,
    required VoidCallback? onTap,
    required bool desktop,
  }) {
    if (desktop) {
      return DesktopHoverButton(
        label: label,
        icon: icon,
        active: active,
        loading: busy,
        variant: DesktopButtonVariant.secondary,
        height: 38,
        borderRadius: 10,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        fontSize: 13,
        onTap: onTap,
      );
    }
    final fg = active ? LiquidTokens.accentStrong(context) : LiquidTokens.ink(context);
    final bg = active ? LiquidTokens.accentSoft(context) : LiquidTokens.solid(context);
    final borderColor = active
        ? LiquidTokens.accent(context).withValues(alpha: 0.42)
        : LiquidTokens.separator(context);
    return LiquidSpringControl(
      onTap: busy ? null : onTap,
      child: Opacity(
        opacity: (onTap == null && !busy) ? 0.55 : 1.0,
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: borderColor, width: 0.8),
          ),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (busy)
                CupertinoActivityIndicator(radius: 6.5, color: fg)
              else
                Icon(icon, size: 15, color: fg),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCompactSecondaryGrid(BuildContext context, List<Widget> buttons) {
    if (buttons.isEmpty) return const SizedBox.shrink();
    final rows = <List<Widget>>[];
    if (buttons.length <= 3) {
      rows.add(buttons);
    } else if (buttons.length == 4) {
      rows.add(buttons.sublist(0, 2));
      rows.add(buttons.sublist(2, 4));
    } else {
      for (var i = 0; i < buttons.length; i += 3) {
        final end = (i + 3 < buttons.length) ? i + 3 : buttons.length;
        rows.add(buttons.sublist(i, end));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var r = 0; r < rows.length; r++) ...[
          if (r > 0) const SizedBox(height: 8),
          Row(
            children: [
              for (var c = 0; c < rows[r].length; c++) ...[
                if (c > 0) const SizedBox(width: 8),
                Expanded(child: rows[r][c]),
              ],
            ],
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final pluginState = ref.watch(pluginControllerProvider);
    final plugin = pluginState.plugins.where((p) => p.key == widget.pluginKey).firstOrNull ??
        ref.read(pluginControllerProvider.notifier).pluginByKey(widget.pluginKey);
    final i18n = ref.watch(appI18nProvider);
    final isBlurPrivacy = ref.watch(
      hybridControllerProvider.select((s) => s.settings.coverPrivacyMode == CoverPrivacyMode.blur),
    );
    final desktop = isDesktopLayout(context);
    if (plugin == null) {
      return const CupertinoPageScaffold(
        navigationBar: CupertinoNavigationBar(middle: Text('详情')),
        child: Center(child: Text('插件不存在')),
      );
    }

    Widget body;
    if (_loading) {
      body = const Center(child: CupertinoActivityIndicator(radius: 12));
    } else if (_error != null) {
      body = PluginErrorView(
        error: _error!,
        onRetry: _load,
        onOpenAccount: () async {
          await showPluginAccountSheet(context, ref, plugin);
          if (mounted) unawaited(_load());
        },
        onSolveChallenge: () async {
          final challengeUrl = plugin.manifest.homepage.isNotEmpty
              ? plugin.manifest.homepage
              : (plugin.manifest.domains.isNotEmpty
                  ? 'https://${plugin.manifest.domains.first}'
                  : '');
          if (challengeUrl.isEmpty) return;
          final bridge = await ref.read(pluginControllerProvider.notifier).bridgeFor(plugin.key);
          if (!context.mounted) return;
          final ok = await BrowserTransport.instance.openInteractiveBrowser(
            context: context,
            plugin: plugin,
            bridge: bridge,
            initialUrl: challengeUrl,
            mode: BrowserSessionMode.challenge,
          );
          if (ok && mounted) {
            unawaited(_load());
          }
        },
      );
    } else {
      final d = _detail!;
      final workMediaType = resolvePluginWorkMediaType(
        manifest: plugin.manifest,
        detail: d,
        preview: widget.preview,
      );
      final chapters = d.effectiveChapters;
      final hasMixedChapters = chapters.any(
        (c) =>
            resolvePluginWorkMediaType(
              manifest: plugin.manifest,
              detail: d,
              preview: widget.preview,
              chapter: c,
            ) !=
            workMediaType,
      );
      final normalizedCategory = plugin.manifest.category.trim().toLowerCase();
      final isLive = normalizedCategory == 'live';
      final isAsmr = normalizedCategory == 'asmr';
      final libState = ref.watch(pluginLibraryProvider);
      final isFav = libState.isFavorite(plugin.key, d.id);
      final offlineAlbums = ref.watch(hybridControllerProvider.select((s) => s.offlineAlbums));
      final gridSetting = ref.watch(hybridControllerProvider.select((s) => s.settings.gridColumns));
      final storageAlbumId = pluginOfflineAlbumId(plugin.key, d.id);
      final offlineGroup =
          offlineAlbums.where((g) => g.albumId == storageAlbumId).firstOrNull;
      final isOfflineDownloading = offlineGroup?.hasActiveDownload == true;
      final isOfflineDone = offlineGroup != null && offlineGroup.chapters.isNotEmpty && !isOfflineDownloading;
      final downloadLabel = _downloadBusy
          ? '解析中…'
          : (isOfflineDownloading
              ? '下载 ${(offlineGroup!.activeProgress * 100).round()}%'
              : (isOfflineDone ? '已下载' : '下载'));
      final savedProg = libState.progressFor(plugin.key, d.id);
      final progHint = switch (savedProg) {
        null => null,
        PluginProgressRecord p when p.mediaType == PluginMediaType.video =>
          '上次播放至 ${(p.positionSeconds ~/ 60).toString().padLeft(2, '0')}:${(p.positionSeconds % 60).toString().padLeft(2, '0')}',
        PluginProgressRecord p when p.mediaType == PluginMediaType.novel =>
          '上次阅读至第 ${p.pageIndex + 1} 章 · ${(p.scrollRatio * 100).round()}%',
        PluginProgressRecord p => '上次看到第 ${p.pageIndex + 1} 页',
      };
      final isLandscapeCover =
          workMediaType == PluginMediaType.video || (d.coverAspect ?? 0) > 1.2;
      final coverW = isLandscapeCover ? (desktop ? 240.0 : 148.0) : (desktop ? 168.0 : 112.0);
      final coverH = isLandscapeCover ? (desktop ? 135.0 : 92.0) : (desktop ? 232.0 : 156.0);
      final metaSummary = [
        if (d.category.isNotEmpty) i18n.td(d.category),
        if (d.views != null && d.views! > 0) '${formatPluginCount(d.views!)}次观看',
        if (d.uploaded.isNotEmpty) d.uploaded,
        if (d.likes.isNotEmpty) '👍 ${d.likes}',
        if (d.pages != null) '${d.pages} 页',
      ].join(' · ');
      final relatedItems = d.related.isNotEmpty ? d.related : _extraRelated;
      final primaryCoverUrl = d.cover.isNotEmpty ? d.cover : (widget.preview?.cover ?? '');
      final coverFallbackUrls = <String>[
        if (d.cover.isNotEmpty &&
            widget.preview?.cover.isNotEmpty == true &&
            widget.preview!.cover != d.cover)
          widget.preview!.cover,
      ];
      final primaryTarget = savedProg != null
          ? (chapters.where((c) => c.id == savedProg.chapterId).firstOrNull ?? chapters.first)
          : chapters.first;
      final primaryMediaType = resolvePluginWorkMediaType(
        manifest: plugin.manifest,
        detail: d,
        preview: widget.preview,
        chapter: primaryTarget,
      );
      final primaryLabel = isLive
          ? '进入直播间'
          : isAsmr
              ? (progHint != null ? '继续收听' : '开始收听')
              : (progHint != null
                  ? (primaryMediaType == PluginMediaType.video ? '继续播放' : '继续阅读')
                  : (primaryMediaType == PluginMediaType.novel
                      ? '开始阅读'
                      : (primaryMediaType == PluginMediaType.video ? '播放' : '开始浏览')));
      final primaryIcon = isLive
          ? CupertinoIcons.dot_radiowaves_left_right
          : isAsmr
              ? CupertinoIcons.headphones
              : (primaryMediaType == PluginMediaType.video
                  ? CupertinoIcons.play_fill
                  : CupertinoIcons.book_fill);

      void openPrimary() {
        _openChapter(plugin, d, primaryTarget);
      }

      final secondaryActions = <({
        IconData icon,
        String label,
        bool active,
        bool busy,
        VoidCallback? onTap,
      })>[
        (
          icon: isFav ? CupertinoIcons.bookmark_fill : CupertinoIcons.bookmark,
          label: isFav ? '已本地收藏' : '本地收藏',
          active: isFav,
          busy: false,
          onTap: () => unawaited(
                ref.read(pluginLibraryProvider.notifier).toggleFavorite(
                      sourceKey: plugin.key,
                      workId: d.id,
                      mediaType: workMediaType,
                      title: d.title,
                      cover: d.cover.isNotEmpty ? d.cover : (widget.preview?.cover ?? ''),
                      authors: d.authors.isNotEmpty
                          ? d.authors
                          : (widget.preview?.authors ?? const []),
                      category: d.category.isNotEmpty
                          ? d.category
                          : (widget.preview?.category ?? ''),
                    ),
              ),
        ),
        if (!isLive)
          (
            icon: isOfflineDone
                ? CupertinoIcons.checkmark_alt_circle_fill
                : CupertinoIcons.arrow_down_to_line,
            label: downloadLabel,
            active: isOfflineDone || isOfflineDownloading,
            busy: _downloadBusy,
            onTap: _downloadBusy ? null : () => unawaited(_handleDownloadTap(plugin, d)),
          ),
        if (plugin.manifest.capabilities.interaction)
          (
            icon: _originFavorited == true ? CupertinoIcons.star_fill : CupertinoIcons.star,
            label: _originFavBusy ? '同步中…' : (_originFavorited == true ? '已原站收藏' : '原站收藏'),
            active: _originFavorited == true,
            busy: _originFavBusy,
            onTap: _originFavBusy ? null : () => unawaited(_toggleOriginFavorite(plugin, d)),
          ),
        if (plugin.manifest.capabilities.interaction &&
            plugin.manifest.capabilities.favoriteFolders)
          (
            icon: CupertinoIcons.folder,
            label: '管理收藏夹',
            active: false,
            busy: false,
            onTap: _originFavBusy ? null : () => unawaited(_manageOriginFolders(plugin, d)),
          ),
        if (plugin.manifest.capabilities.interaction && _originSubscribed != null)
          (
            icon: _originSubscribed == true ? CupertinoIcons.bell_fill : CupertinoIcons.bell,
            label: _originSubBusy ? '同步中…' : (_originSubscribed == true ? '已订阅' : '订阅作者'),
            active: _originSubscribed == true,
            busy: _originSubBusy,
            onTap: _originSubBusy ? null : () => unawaited(_toggleOriginSubscribe(plugin, d)),
          ),
      ];

      final secondaryWidgets = [
        for (final act in secondaryActions)
          _buildSecondaryActionButton(
            context,
            icon: act.icon,
            label: act.label,
            active: act.active,
            busy: act.busy,
            onTap: act.onTap,
            desktop: desktop,
          ),
      ];

      final relatedLandscape = relatedItems.any((it) => it.coverAspect != null)
          ? relatedItems
                      .where((it) => it.coverAspect != null && it.coverAspect! > 1.15)
                      .length *
                  2 >=
              relatedItems.where((it) => it.coverAspect != null).length
          : (relatedItems.isNotEmpty
              ? relatedItems
                          .where(
                            (it) =>
                                resolvePluginWorkMediaType(
                                  manifest: plugin.manifest,
                                  preview: it,
                                ) ==
                                PluginMediaType.video,
                          )
                          .length *
                      2 >=
                  relatedItems.length
              : workMediaType == PluginMediaType.video);

      body = SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(desktop ? 28 : 16, 16, desktop ? 28 : 16, 48),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (primaryCoverUrl.isNotEmpty) ...[
                      PluginCoverImage(
                        pluginKey: plugin.key,
                        url: primaryCoverUrl,
                        fallbackUrls: coverFallbackUrls,
                        width: coverW,
                        height: coverH,
                        borderRadius: 14,
                        fallbackIcon: pluginMediaTypeIcon(workMediaType),
                        tapToPreview: true,
                      ),
                      const SizedBox(width: 16),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            i18n.td(d.title),
                            style: TextStyle(
                              fontSize: desktop ? 22 : 17.5,
                              fontWeight: FontWeight.w700,
                              height: 1.3,
                              color: LiquidTokens.ink(context),
                            ),
                          ),
                          if (plugin.manifest.type == PluginMediaType.mixed) ...[
                            const SizedBox(height: 6),
                            PluginMediaTypeBadge(mediaType: workMediaType),
                          ],
                          if (d.subtitle.isNotEmpty && d.subtitle != d.title) ...[
                            const SizedBox(height: 4),
                            Text(
                              i18n.td(d.subtitle),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: LiquidTokens.muted(context),
                              ),
                            ),
                          ],
                          const SizedBox(height: 8),
                          if (d.authors.isNotEmpty) ...[
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final author in d.authors)
                                  MouseRegion(
                                    cursor: SystemMouseCursors.click,
                                    child: CupertinoButton(
                                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                      minimumSize: Size.zero,
                                      color: LiquidTokens.elevated(context),
                                      borderRadius: BorderRadius.circular(999),
                                      onPressed: () => _openAuthorSearch(plugin, d, author),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            CupertinoIcons.person,
                                            size: 12.5,
                                            color: LiquidTokens.accentStrong(context),
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            i18n.td(author),
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                              color: LiquidTokens.ink(context),
                                            ),
                                          ),
                                          const SizedBox(width: 2),
                                          Icon(
                                            CupertinoIcons.chevron_right,
                                            size: 11,
                                            color: LiquidTokens.muted(context),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                          if (d.uploader.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              '上传：${i18n.td(d.uploader)}',
                              style: TextStyle(fontSize: 12.5, color: LiquidTokens.muted(context)),
                            ),
                          ],
                          if (metaSummary.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              metaSummary,
                              style: TextStyle(fontSize: 12.5, color: LiquidTokens.muted(context)),
                            ),
                          ],
                          if (progHint != null) ...[
                            const SizedBox(height: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: LiquidTokens.accentSoft(context),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                progHint,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: LiquidTokens.accentStrong(context),
                                ),
                              ),
                            ),
                          ],
                          if (desktop) ...[
                            const SizedBox(height: 16),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                if (chapters.isNotEmpty)
                                  DesktopHoverButton(
                                    label: primaryLabel,
                                    icon: primaryIcon,
                                    variant: DesktopButtonVariant.primary,
                                    height: 38,
                                    borderRadius: 10,
                                    padding: const EdgeInsets.symmetric(horizontal: 20),
                                    fontSize: 13.5,
                                    onTap: openPrimary,
                                  ),
                                ...secondaryWidgets,
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
                if (!desktop) ...[
                  const SizedBox(height: 14),
                  if (chapters.isNotEmpty) ...[
                    LiquidSpringControl(
                      onTap: openPrimary,
                      child: Container(
                        height: 44,
                        decoration: BoxDecoration(
                          color: LiquidTokens.scene(context),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        alignment: Alignment.center,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(primaryIcon, size: 16, color: CupertinoColors.white),
                            const SizedBox(width: 7),
                            Text(
                              primaryLabel,
                              style: const TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                                color: CupertinoColors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  _buildCompactSecondaryGrid(context, secondaryWidgets),
                ],
                if (d.description.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  _buildDescriptionCard(
                    context,
                    i18n: i18n,
                    rawDescription: d.description,
                    isArticle: normalizedCategory == 'feed' ||
                        workMediaType == PluginMediaType.novel ||
                        plugin.manifest.type == PluginMediaType.mixed,
                  ),
                ],
                if (d.tags.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  for (final group in d.tags) ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        group.label,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: LiquidTokens.muted(context),
                        ),
                      ),
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final tag in group.tags)
                          CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                            minimumSize: Size.zero,
                            color: LiquidTokens.accentSoft(context),
                            borderRadius: BorderRadius.circular(999),
                            onPressed: () {
                              Navigator.of(context).push(
                                CupertinoPageRoute(
                                  builder: (_) => PluginBrowseScreen(
                                    pluginKey: plugin.key,
                                    initialQuery: tag.keyword.isNotEmpty ? tag.keyword : null,
                                    initialFilters: tag.filters.isNotEmpty ? tag.filters : null,
                                  ),
                                ),
                              );
                            },
                            child: Text(
                              i18n.td(tag.name),
                              style: TextStyle(
                                fontSize: 12,
                                color: LiquidTokens.accentStrong(context),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                  ],
                ],
                if (chapters.length > 1) ...[
                  const SizedBox(height: 14),
                  Text(
                    isAsmr
                        ? '音轨 / 分集 (${chapters.length})'
                        : '章节 / 目录 (${chapters.length})',
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                  if (hasMixedChapters) ...[
                    const SizedBox(height: 4),
                    Text(
                      _formatMixedChapterSummary(
                        manifest: plugin.manifest,
                        detail: d,
                        chapters: chapters,
                      ),
                      style: TextStyle(
                        fontSize: 12,
                        color: LiquidTokens.muted(context),
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  LiquidSolidCard(
                    padding: EdgeInsets.zero,
                    child: Column(
                      children: [
                        for (var i = 0; i < chapters.length; i++) ...[
                          Builder(
                            builder: (_) {
                              final chType = resolvePluginWorkMediaType(
                                manifest: plugin.manifest,
                                detail: d,
                                preview: widget.preview,
                                chapter: chapters[i],
                              );
                              return CupertinoListTile(
                                leading: hasMixedChapters
                                    ? Icon(
                                        _mixedChapterIcon(chType),
                                        size: 18,
                                        color: LiquidTokens.accentStrong(context),
                                      )
                                    : null,
                                title: Text(
                                  i18n.td(chapters[i].title),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 14),
                                ),
                                trailing: hasMixedChapters
                                    ? Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          PluginMediaTypeBadge(
                                            mediaType: chType,
                                            compact: true,
                                          ),
                                          const SizedBox(width: 6),
                                          const Icon(CupertinoIcons.chevron_right, size: 15),
                                        ],
                                      )
                                    : const Icon(CupertinoIcons.chevron_right, size: 15),
                                onTap: () => _openChapter(plugin, d, chapters[i]),
                              );
                            },
                          ),
                          if (i < chapters.length - 1)
                            Container(height: 0.7, color: LiquidTokens.separator(context)),
                        ],
                      ],
                    ),
                  ),
                ],
                if (d.series.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${d.seriesTitle.isNotEmpty ? i18n.td(d.seriesTitle) : (d.authors.isNotEmpty ? '${i18n.td(d.authors.first)} · 相关作品' : '系列作品')} (${d.series.length})',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (d.authors.isNotEmpty)
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          minimumSize: Size.zero,
                          onPressed: () => _openAuthorSearch(plugin, d, d.authors.first),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '查看作者全部',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: LiquidTokens.accentStrong(context),
                                ),
                              ),
                              Icon(
                                CupertinoIcons.chevron_right,
                                size: 12,
                                color: LiquidTokens.accentStrong(context),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 176,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: d.series.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 10),
                      itemBuilder: (ctx, idx) {
                        final item = d.series[idx];
                        final itemType = resolvePluginWorkMediaType(
                          manifest: plugin.manifest,
                          preview: item,
                        );
                        final isCurrent = item.id == d.id;
                        final meta = [
                          if (item.authors.isNotEmpty) item.authors.first,
                          if (item.uploaded.isNotEmpty) item.uploaded,
                        ].join(' · ');
                        return MouseRegion(
                          cursor: isCurrent ? SystemMouseCursors.basic : SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: isCurrent
                                ? null
                                : () => Navigator.of(ctx).push(
                                      CupertinoPageRoute(
                                        builder: (_) => PluginDetailScreen(
                                          pluginKey: plugin.key,
                                          workId: item.id,
                                          preview: item.mediaType != null
                                              ? item
                                              : item.withMediaType(itemType),
                                        ),
                                      ),
                                    ),
                            child: Container(
                              width: 172,
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                color: LiquidTokens.solid(ctx),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: isCurrent
                                      ? LiquidTokens.accentStrong(ctx)
                                      : LiquidTokens.separator(ctx).withValues(alpha: 0.45),
                                  width: isCurrent ? 1.5 : 0.6,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  SizedBox(
                                    height: 98,
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        PluginCoverImage(
                                          pluginKey: plugin.key,
                                          url: item.cover,
                                          borderRadius: 8,
                                          fallbackIcon: pluginMediaTypeIcon(itemType),
                                        ),
                                        if (isCurrent)
                                          Positioned(
                                            top: 5,
                                            left: 5,
                                            child: Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                              decoration: BoxDecoration(
                                                color: LiquidTokens.accentStrong(ctx),
                                                borderRadius: BorderRadius.circular(6),
                                              ),
                                              child: const Text(
                                                '当前',
                                                style: TextStyle(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w700,
                                                  color: CupertinoColors.white,
                                                ),
                                              ),
                                            ),
                                          ),
                                        if (item.duration.isNotEmpty)
                                          Positioned(
                                            right: (isBlurPrivacy && item.cover.trim().isNotEmpty) ? 40 : 5,
                                            bottom: (isBlurPrivacy && item.cover.trim().isNotEmpty) ? 8 : 5,
                                            child: IgnorePointer(
                                              child: PluginCoverDurationBadge(duration: item.duration),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    i18n.td(item.title),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      height: 1.25,
                                      color: LiquidTokens.ink(ctx),
                                    ),
                                  ),
                                  if (meta.isNotEmpty) ...[
                                    const Spacer(),
                                    Text(
                                      i18n.td(meta),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        color: LiquidTokens.muted(ctx),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
                if (_relatedLoading && relatedItems.isEmpty) ...[
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      const CupertinoActivityIndicator(radius: 8),
                      const SizedBox(width: 8),
                      Text(
                        '相关推荐加载中…',
                        style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
                      ),
                    ],
                  ),
                ] else if (relatedItems.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Text(
                    '相关推荐 (${relatedItems.length})',
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 10),
                  LayoutBuilder(
                    builder: (layoutCtx, constraints) {
                      final metrics = resolvePluginGridMetrics(
                        viewportWidth: MediaQuery.sizeOf(layoutCtx).width,
                        contentWidth: constraints.maxWidth,
                        gridColumns: gridSetting,
                        desktop: desktop,
                        landscape: relatedLandscape,
                      );
                      final isCompact = !desktop && metrics.crossAxisCount >= 3;
                      final isUltraCompact = !desktop && metrics.crossAxisCount >= 4;
                      final relatedMetas = relatedItems
                          .map(
                            (item) => [
                              if (item.authors.isNotEmpty) item.authors.first,
                              if (item.views != null && item.views! > 0) '${formatPluginCount(item.views!)}次',
                              if (item.likes.isNotEmpty) '👍 ${item.likes}',
                              if (item.uploaded.isNotEmpty) item.uploaded,
                            ].join(' · '),
                          )
                          .toList(growable: false);
                      final hasAnyRelatedMeta = relatedMetas.any((s) => s.isNotEmpty);
                      return GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: metrics.crossAxisCount,
                          mainAxisSpacing: metrics.mainAxisSpacing,
                          crossAxisSpacing: metrics.crossAxisSpacing,
                          childAspectRatio: metrics.childAspectRatio,
                        ),
                        itemCount: relatedItems.length,
                        itemBuilder: (ctx, idx) {
                          final item = relatedItems[idx];
                          final itemType = resolvePluginWorkMediaType(
                            manifest: plugin.manifest,
                            preview: item,
                          );
                          final meta = relatedMetas[idx];
                          return MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () => Navigator.of(ctx).push(
                                CupertinoPageRoute(
                                  builder: (_) => PluginDetailScreen(
                                    pluginKey: plugin.key,
                                    workId: item.id,
                                    preview: item.mediaType != null
                                        ? item
                                        : item.withMediaType(itemType),
                                  ),
                                ),
                              ),
                              child: LiquidSolidCard(
                                borderRadius: isCompact ? 10 : 12,
                                padding: EdgeInsets.all(isUltraCompact ? 4 : (isCompact ? 5 : 6)),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      child: item.duration.isNotEmpty
                                          ? Stack(
                                              fit: StackFit.expand,
                                              children: [
                                                PluginCoverImage(
                                                  pluginKey: plugin.key,
                                                  url: item.cover,
                                                  borderRadius: isCompact ? 6.5 : 8,
                                                  allowPreview: !isUltraCompact,
                                                  fallbackIcon: pluginMediaTypeIcon(itemType),
                                                ),
                                                Positioned(
                                                  right: (isBlurPrivacy && !isUltraCompact && item.cover.trim().isNotEmpty) ? 40 : (isCompact ? 4 : 5),
                                                  bottom: (isBlurPrivacy && !isUltraCompact && item.cover.trim().isNotEmpty) ? 8 : (isCompact ? 4 : 5),
                                                  child: IgnorePointer(
                                                    child: PluginCoverDurationBadge(duration: item.duration),
                                                  ),
                                                ),
                                              ],
                                            )
                                          : PluginCoverImage(
                                              pluginKey: plugin.key,
                                              url: item.cover,
                                              borderRadius: isCompact ? 6.5 : 8,
                                              allowPreview: !isUltraCompact,
                                              fallbackIcon: pluginMediaTypeIcon(itemType),
                                            ),
                                    ),
                                    SizedBox(height: isCompact ? 4 : 6),
                                    FixedLineTextSlot(
                                      text: i18n.td(item.title),
                                      lines: (isUltraCompact && relatedLandscape) ? 1 : 2,
                                      style: TextStyle(
                                        fontSize: isUltraCompact ? 10.5 : (isCompact ? 11.2 : 12),
                                        fontWeight: FontWeight.w600,
                                        height: 1.22,
                                        color: LiquidTokens.ink(ctx),
                                      ),
                                    ),
                                    if (hasAnyRelatedMeta) ...[
                                      const SizedBox(height: 2),
                                      FixedLineTextSlot(
                                        text: meta.isNotEmpty ? i18n.td(meta) : '',
                                        lines: 1,
                                        style: TextStyle(
                                          fontSize: isUltraCompact ? 9.5 : 10.5,
                                          height: 1.22,
                                          color: LiquidTokens.muted(ctx),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
                  if (d.related.isEmpty && _relatedHasNext) ...[
                    const SizedBox(height: 10),
                    Center(
                      child: CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 7),
                        minimumSize: Size.zero,
                        color: LiquidTokens.elevated(context),
                        borderRadius: BorderRadius.circular(999),
                        onPressed: _relatedLoadingMore
                            ? null
                            : () => unawaited(_loadRelated(loadMore: true)),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_relatedLoadingMore) ...[
                              const CupertinoActivityIndicator(radius: 7),
                              const SizedBox(width: 6),
                            ],
                            Text(
                              _relatedLoadingMore ? '加载中…' : '加载更多推荐',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: LiquidTokens.ink(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
                if (_commentsLoading) ...[
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      const CupertinoActivityIndicator(radius: 8),
                      const SizedBox(width: 8),
                      Text(
                        '评论加载中…',
                        style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
                      ),
                    ],
                  ),
                ] else if (_commentsError != null) ...[
                  const SizedBox(height: 20),
                  const Text(
                    '评论',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 8),
                  LiquidSolidCard(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Icon(
                          CupertinoIcons.exclamationmark_triangle,
                          size: 18,
                          color: LiquidTokens.muted(context),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _commentsError is PluginException
                                ? (_commentsError as PluginException).message
                                : '评论加载失败',
                            style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
                          ),
                        ),
                        const SizedBox(width: 8),
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                          minimumSize: Size.zero,
                          color: LiquidTokens.accentSoft(context),
                          borderRadius: BorderRadius.circular(999),
                          onPressed: () => unawaited(_loadComments(loadMore: false)),
                          child: Text(
                            '重试',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: LiquidTokens.accentStrong(context),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ] else if (_commentItems.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Text(
                    '评论 (${_commentItems.length})',
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 10),
                  for (final c in _commentItems) ...[
                    _buildCommentItem(context, i18n, c),
                    const SizedBox(height: 8),
                  ],
                  if (_commentsHasNext) ...[
                    const SizedBox(height: 4),
                    Center(
                      child: CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 7),
                        minimumSize: Size.zero,
                        color: LiquidTokens.elevated(context),
                        borderRadius: BorderRadius.circular(999),
                        onPressed: _commentsLoadingMore
                            ? null
                            : () => unawaited(_loadComments(loadMore: true)),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_commentsLoadingMore) ...[
                              const CupertinoActivityIndicator(radius: 7),
                              const SizedBox(width: 6),
                            ],
                            Text(
                              _commentsLoadingMore ? '加载中…' : '加载更多评论',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: LiquidTokens.ink(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ] else if (plugin.manifest.capabilities.comments) ...[
                  const SizedBox(height: 20),
                  Text(
                    '暂无评论',
                    style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    final hasExternalUrl =
        _detail != null && _validExternalUri(_detail!.url) != null;

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      navigationBar: CupertinoNavigationBar(
        middle: Text(
          i18n.td(_detail?.title ?? widget.preview?.title ?? '详情'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: hasExternalUrl
            ? CupertinoButton(
                padding: EdgeInsets.zero,
                minimumSize: const Size(32, 32),
                onPressed: () => unawaited(_showExternalUrlSheet(_detail!)),
                child: const Icon(CupertinoIcons.ellipsis_circle, size: 22),
              )
            : null,
        backgroundColor: LiquidTokens.tintedGlassFill(context),
      ),
      child: SafeArea(
        child: Stack(
          children: [
            body,
            if (_actionBanner != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 24,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0xCC000000),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        _actionBanner!,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: CupertinoColors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
