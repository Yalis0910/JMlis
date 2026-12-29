import 'dart:async';
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/repositories/offline_plugin_delegate.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/liquid_glass.dart';
import 'novel_actions.dart';
import 'novel_list_screen.dart';
import 'novel_reader_screen.dart';

enum _NovelDetailTab { intro, chapters, comments }

class NovelDetailScreen extends ConsumerStatefulWidget {
  final String novelId;

  const NovelDetailScreen({super.key, required this.novelId});

  @override
  ConsumerState<NovelDetailScreen> createState() => _NovelDetailScreenState();
}

class _NovelDetailScreenState extends ConsumerState<NovelDetailScreen> {
  NovelDetailModel? _detail;
  List<CommentItemModel> _comments = const [];
  int _commentTotal = 0;
  int _commentPageSize = 5;
  bool _loading = true;
  bool _commentsLoading = false;
  int _commentPage = 1;
  bool _reverse = false;
  bool _showAllChapters = false;
  bool _likeBusy = false;
  bool _favBusy = false;
  bool _localFavBusy = false;
  List<String> _localShelfIds = const [];
  String? _error;
  String? _actionBanner;
  Timer? _bannerTimer;
  _NovelDetailTab _activeTab = _NovelDetailTab.intro;

  String get _localShelfKey => 'novel:${widget.novelId}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
      _loadLocalShelfStatus();
    });
  }

  @override
  void dispose() {
    _bannerTimer?.cancel();
    super.dispose();
  }

  void _showActionBanner(String message) {
    _bannerTimer?.cancel();
    setState(() => _actionBanner = message);
    _bannerTimer = Timer(const Duration(milliseconds: 1800), () {
      if (mounted) setState(() => _actionBanner = null);
    });
  }

  void _showErrorDialog(String title, Object err) {
    if (!mounted) return;
    final i18n = ref.read(appI18nProvider);
    showCupertinoDialog<void>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(title),
        content: Text('$err'.replaceFirst('Exception: ', '')),
        actions: [
          CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx)),
        ],
      ),
    );
  }

  Future<void> _copyNovelId(String rawId) async {
    final cleanId = rawId.trim();
    if (cleanId.isEmpty) return;
    final i18n = ref.read(appI18nProvider);
    await Clipboard.setData(ClipboardData(text: cleanId));
    if (!mounted) return;
    _showActionBanner(i18n.fmt(i18n.s.copiedIdTpl, {'id': cleanId}));
  }

  Future<void> _loadLocalShelfStatus() async {
    try {
      final ids = await ref.read(hybridControllerProvider.notifier).listAlbumShelves(_localShelfKey);
      if (mounted) setState(() => _localShelfIds = ids);
    } catch (_) {}
  }

  Future<void> _handleLocalFavTap(NovelDetailModel d) async {
    if (_localFavBusy) return;
    if (_localShelfIds.isNotEmpty) {
      await _openLocalShelfPicker(d);
      return;
    }
    final i18n = ref.read(appI18nProvider);
    final ctrl = ref.read(hybridControllerProvider.notifier);
    setState(() => _localFavBusy = true);
    try {
      final res = await ctrl.toggleDefaultLocalFavorite(
        albumId: _localShelfKey,
        title: d.name,
        author: d.author,
        coverUrl: sanitizeNovelShelfCoverUrl(d.coverUrl),
        tags: d.tags,
        defaultShelfName: i18n.s.defaultLocalFavShelfName,
      );
      if (mounted) {
        setState(() => _localShelfIds = res.shelfIds);
        _showActionBanner(i18n.s.localFavAddedDetailHint);
      }
    } catch (e) {
      _showErrorDialog(i18n.s.favOpFailed, e);
    } finally {
      if (mounted) setState(() => _localFavBusy = false);
    }
  }

  Future<void> _openLocalShelfPicker(NovelDetailModel d) async {
    final updated = await showLocalShelfPickerSheet(
      context: context,
      ref: ref,
      albumId: _localShelfKey,
      title: d.name,
      author: d.author,
      coverUrl: sanitizeNovelShelfCoverUrl(d.coverUrl),
      tags: d.tags,
      onShelfIdsChanged: (ids) {
        if (mounted) setState(() => _localShelfIds = ids);
      },
    );
    if (mounted && updated != null) {
      setState(() => _localShelfIds = updated);
    }
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final d = await src.getNovelDetail(widget.novelId);
      ({List<CommentItemModel> comments, int total, int page})? cmtRes;
      try {
        cmtRes = await src.getNovelComments(widget.novelId, page: 1);
      } catch (_) {
        cmtRes = null;
      }
      if (mounted) {
        setState(() {
          _detail = d;
          if (cmtRes != null) {
            _comments = cmtRes.comments;
            _commentTotal = cmtRes.total;
            _commentPage = 1;
            if (cmtRes.comments.isNotEmpty && cmtRes.total > cmtRes.comments.length) {
              _commentPageSize = cmtRes.comments.length;
            }
          } else {
            _comments = d.comments;
            _commentTotal = d.comments.length;
            _commentPage = 1;
          }
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted && !silent) {
        setState(() {
          _error = '$e'.replaceFirst('Exception: ', '');
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadCommentsPage(int page) async {
    setState(() => _commentsLoading = true);
    try {
      final res = await ref.read(hybridControllerProvider.notifier).activeSource.getNovelComments(
            widget.novelId,
            page: page,
          );
      if (mounted) {
        setState(() {
          _comments = res.comments;
          _commentTotal = res.total;
          _commentPage = page;
          if (page == 1 && res.comments.isNotEmpty && res.total > res.comments.length) {
            _commentPageSize = res.comments.length;
          }
          _commentsLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _commentsLoading = false);
    }
  }

  Future<void> _toggleLike() async {
    if (_likeBusy) return;
    final i18n = ref.read(appI18nProvider);
    final hybrid = ref.read(hybridControllerProvider);
    if (!hybrid.account.isLoggedIn) {
      final ok = await showAccountLoginSheet(context, ref);
      if (!ok) return;
    }
    setState(() => _likeBusy = true);
    try {
      await ref.read(hybridControllerProvider.notifier).activeSource.toggleNovelLike(widget.novelId);
      await _load(silent: true);
    } catch (e) {
      _showErrorDialog(i18n.s.favOpFailed, e);
    } finally {
      if (mounted) setState(() => _likeBusy = false);
    }
  }

  Future<void> _toggleFavorite() async {
    if (_favBusy) return;
    final i18n = ref.read(appI18nProvider);
    setState(() => _favBusy = true);
    try {
      final res = await toggleNovelCloudFavorite(
        context,
        ref,
        novelId: widget.novelId,
        currentIsFavorite: _detail?.isFavorite,
      );
      if (!mounted || res.cancelled) return;
      if (res.message.isNotEmpty) {
        _showActionBanner(res.message);
      }
      await _load(silent: true);
    } catch (e) {
      _showErrorDialog(i18n.s.favOpFailed, e);
    } finally {
      if (mounted) setState(() => _favBusy = false);
    }
  }

  Future<void> _openPostComment({CommentItemModel? replyTo}) async {
    final i18n = ref.read(appI18nProvider);
    final hybrid = ref.read(hybridControllerProvider);
    if (!hybrid.account.isLoggedIn) {
      final ok = await showAccountLoginSheet(context, ref);
      if (!ok) return;
    }
    if (!mounted) return;

    final src = ref.read(hybridControllerProvider.notifier).activeSource;
    final ctrl = TextEditingController();
    String? submitError;
    bool submitting = false;
    final sent = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => CupertinoAlertDialog(
          title: Text(
            replyTo != null
                ? i18n.fmt(i18n.s.replyToTpl, {
                    'user': replyTo.username.isEmpty ? i18n.s.anonymousReader : i18n.td(replyTo.username),
                  })
                : i18n.s.postCommentTitle,
          ),
          content: Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CupertinoTextField(
                  controller: ctrl,
                  placeholder: i18n.s.commentPlaceholder,
                  maxLines: 3,
                ),
                if (submitError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    submitError!,
                    style: const TextStyle(color: CupertinoColors.destructiveRed, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            CupertinoDialogAction(child: Text(i18n.s.cancel), onPressed: () => Navigator.pop(ctx, false)),
            CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: submitting
                  ? null
                  : () async {
                      final txt = ctrl.text.trim();
                      if (txt.isEmpty) return;
                      setDialogState(() {
                        submitting = true;
                        submitError = null;
                      });
                      try {
                        await src.postNovelComment(
                          widget.novelId,
                          txt,
                          commentId: replyTo?.cid,
                        );
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        if (ctx.mounted) {
                          setDialogState(() {
                            submitting = false;
                            submitError = '$e'.replaceFirst('Exception: ', '');
                          });
                        }
                      }
                    },
              child: Text(i18n.s.send),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
    if (sent == true) {
      await _loadCommentsPage(1);
    }
  }

  Future<void> _handleDownloadNovel(NovelDetailModel d) async {
    if (d.chapters.isEmpty) {
      _showActionBanner('暂无可下载章节');
      return;
    }
    final ctrl = ref.read(hybridControllerProvider.notifier);
    final folders = ref.read(hybridControllerProvider).offlineFolders;
    String? folderId = '';
    if (folders.isNotEmpty) {
      folderId = await showCupertinoModalPopup<String>(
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
      if (folderId == null || !mounted) return;
    }
    final added = await ctrl.enqueueJmNovelOffline(
      d,
      d.chapters,
      folderId: folderId.isEmpty ? null : folderId,
    );
    if (mounted) {
      _showActionBanner(added > 0 ? '已加入本地书架下载队列' : '已在下载队列中');
    }
  }

  Future<void> _openReader(NovelDetailModel d, String chapterId) async {
    await Navigator.of(context, rootNavigator: true).push(
      CupertinoPageRoute(
        builder: (_) => NovelReaderScreen(
          novelId: d.id,
          chapterId: chapterId,
          novelTitle: d.name,
          chapters: d.chapters,
          coverUrl: d.coverUrl,
          author: d.author,
          tags: d.tags,
          initialIsFavorite: d.isFavorite,
        ),
      ),
    );
    if (mounted) {
      _loadLocalShelfStatus();
      _load(silent: true);
    }
  }

  Widget _buildHeroBanner(BuildContext context, NovelDetailModel d, bool showCovers) {
    final i18n = ref.watch(appI18nProvider);
    final statusLabel = d.serialStatus.isNotEmpty
        ? i18n.td(d.serialStatus)
        : (d.isEnd ? i18n.s.novelStatusEnded : i18n.s.novelStatusOngoing);

    return ClipRRect(
      borderRadius: BorderRadius.circular(28),
      child: Stack(
        children: [
          Positioned.fill(
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    LiquidTokens.lightSceneDeep,
                    LiquidTokens.lightScene,
                    Color(0xFF335761),
                  ],
                ),
              ),
            ),
          ),
          if (showCovers && d.coverUrl.isNotEmpty)
            Positioned.fill(
              child: RepaintBoundary(
                child: Opacity(
                  opacity: 0.28,
                  child: ImageFiltered(
                    imageFilter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                    child: ModernCoverImage(
                      coverUrl: d.coverUrl,
                      fallbacks: d.coverFallbacks,
                      headers: d.coverHeaders,
                      borderRadius: 0,
                      allowPreview: false,
                      cacheWidthOverride: 96,
                    ),
                  ),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    LiquidSpringControl(
                      onTap: () => Navigator.of(context).pop(),
                      child: LiquidGlassSurface(
                        variant: LiquidGlassVariant.clear,
                        onDarkScene: true,
                        borderRadius: 999,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(CupertinoIcons.back, size: 16, color: CupertinoColors.white),
                            const SizedBox(width: 4),
                            Text(
                              i18n.s.back,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: CupertinoColors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    LiquidSpringControl(
                      onTap: _likeBusy ? null : _toggleLike,
                      child: LiquidGlassSurface(
                        variant: LiquidGlassVariant.clear,
                        onDarkScene: true,
                        borderRadius: 999,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_likeBusy)
                              const CupertinoActivityIndicator(radius: 7)
                            else
                              Icon(
                                d.liked ? CupertinoIcons.hand_thumbsup_fill : CupertinoIcons.hand_thumbsup,
                                size: 15,
                                color: d.liked ? LiquidTokens.lightIce : CupertinoColors.white,
                              ),
                            const SizedBox(width: 5),
                            Text(
                              d.likes,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: d.liked ? LiquidTokens.lightIce : CupertinoColors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: CupertinoColors.white.withValues(alpha: 0.28),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: CupertinoColors.black.withValues(alpha: 0.36),
                            blurRadius: 20,
                            offset: const Offset(0, 10),
                          ),
                        ],
                      ),
                      child: ModernCoverImage(
                        coverUrl: d.coverUrl,
                        fallbacks: d.coverFallbacks,
                        headers: d.coverHeaders,
                        width: 116,
                        height: 160,
                        borderRadius: 17,
                        tapToPreview: true,
                      ),
                    ),
                    const SizedBox(width: 15),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onLongPress: () => _copyNovelId(d.id.isNotEmpty ? d.id : widget.novelId),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: CupertinoColors.white.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    i18n.fmt(i18n.s.novelCodeTpl, {'id': d.id.isNotEmpty ? d.id : widget.novelId}),
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: LiquidTokens.lightIce,
                                    ),
                                  ),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                                decoration: BoxDecoration(
                                  color: LiquidTokens.lightIce.withValues(alpha: 0.20),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  statusLabel,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: CupertinoColors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            i18n.td(d.name),
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                              height: 1.25,
                              color: CupertinoColors.white,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            [
                              i18n.fmt(i18n.s.viewsCountTpl, {'count': d.totalViews}),
                              i18n.fmt(i18n.s.likesCountTpl, {'count': d.likes}),
                              i18n.fmt(i18n.s.novelChaptersCountTpl, {'count': d.chapters.length}),
                            ].join(' · '),
                            style: TextStyle(
                              fontSize: 12,
                              color: CupertinoColors.white.withValues(alpha: 0.78),
                            ),
                          ),
                          if (d.author.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            GestureDetector(
                              onTap: () => Navigator.of(context).push(
                                CupertinoPageRoute(
                                  builder: (_) => NovelListScreen(initialQuery: d.author),
                                ),
                              ),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: LiquidTokens.lightIce.withValues(alpha: 0.22),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  i18n.fmt(i18n.s.authorBadgeTpl, {'name': i18n.td(d.author)}),
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: LiquidTokens.lightSaltMist,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildIntroSlivers(BuildContext context, NovelDetailModel d) {
    final i18n = ref.watch(appI18nProvider);
    final blockedTags = ref.watch(hybridControllerProvider.select((s) => s.settings.blockedTags));
    final visibleRelated = filterBlockedNovels(d.related, blockedTags).take(12).toList();
    final statusLabel = d.serialStatus.isNotEmpty
        ? i18n.td(d.serialStatus)
        : (d.isEnd ? i18n.s.novelStatusEnded : i18n.s.novelStatusOngoing);

    return [
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (d.tags.isNotEmpty) ...[
                Wrap(
                  spacing: 7,
                  runSpacing: 7,
                  children: [
                    for (final tag in d.tags)
                      GestureDetector(
                        onTap: () => Navigator.of(context).push(
                          CupertinoPageRoute(builder: (_) => NovelListScreen(initialQuery: tag)),
                        ),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: LiquidTokens.solid(context),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: LiquidTokens.separator(context)),
                          ),
                          child: Text(
                            '#${i18n.td(tag)}',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
              ],
              LiquidSolidCard(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(i18n.s.introTitle, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 8),
                    Text(
                      d.description.isNotEmpty ? i18n.td(d.description) : i18n.s.noIntro,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.55,
                        color: LiquidTokens.muted(context),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Container(height: 0.7, color: LiquidTokens.separator(context)),
                    const SizedBox(height: 10),
                    Text(
                      [
                        statusLabel,
                        i18n.fmt(i18n.s.novelChaptersCountTpl, {'count': d.chapters.length}),
                      ].join('   ·   '),
                      style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                    ),
                  ],
                ),
              ),
              if (visibleRelated.isNotEmpty) ...[
                const SizedBox(height: 22),
                Text(i18n.s.novelRelated, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                const SizedBox(height: 12),
                SizedBox(
                  height: 228,
                  child: Builder(
                    builder: (_) {
                      final hasAnyAuthor = visibleRelated.any((rel) => rel.author.isNotEmpty);
                      return ListView.separated(
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(),
                        itemCount: visibleRelated.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 12),
                        itemBuilder: (ctx, i) {
                          final rel = visibleRelated[i];
                          return SizedBox(
                            width: 136,
                            child: LiquidSpringControl(
                              onTap: () => Navigator.of(context).push(
                                CupertinoPageRoute(builder: (_) => NovelDetailScreen(novelId: rel.id)),
                              ),
                              child: LiquidSolidCard(
                                borderRadius: 18,
                                padding: const EdgeInsets.all(8),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: ModernCoverImage(
                                        coverUrl: rel.coverUrl,
                                        fallbacks: rel.coverFallbacks,
                                        headers: rel.coverHeaders,
                                        borderRadius: 13,
                                        width: double.infinity,
                                      ),
                                    ),
                                    const SizedBox(height: 7),
                                    FixedLineTextSlot(
                                      text: i18n.td(rel.name),
                                      lines: 2,
                                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, height: 1.25),
                                    ),
                                    if (hasAnyAuthor) ...[
                                      const SizedBox(height: 2),
                                      FixedLineTextSlot(
                                        text: rel.author.isNotEmpty ? i18n.td(rel.author) : '',
                                        lines: 1,
                                        style: TextStyle(fontSize: 11, height: 1.22, color: LiquidTokens.muted(ctx)),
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
                ),
              ],
            ],
          ),
        ),
      ),
    ];
  }

  List<Widget> _buildChaptersSlivers(
    BuildContext context,
    NovelDetailModel d,
    List<NovelChapterMetaModel> chapters, {
    String? resumeChapterId,
  }) {
    final i18n = ref.watch(appI18nProvider);
    const previewLimit = 20;
    final hasMore = chapters.length > previewLimit;
    final visibleCount = (!hasMore || _showAllChapters) ? chapters.length : previewLimit;

    return [
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  i18n.fmt(i18n.s.novelChaptersCountTpl, {'count': d.chapters.length}),
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                ),
                Row(
                  children: [
                    if (hasMore && !_showAllChapters)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: GestureDetector(
                          onTap: () => setState(() => _showAllChapters = true),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                            decoration: BoxDecoration(
                              color: LiquidTokens.accentSoft(context),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              i18n.s.viewAll,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: LiquidTokens.accentStrong(context),
                              ),
                            ),
                          ),
                        ),
                      ),
                    GestureDetector(
                      onTap: () => setState(() => _reverse = !_reverse),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                        decoration: BoxDecoration(
                          color: LiquidTokens.solid(context),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: LiquidTokens.separator(context)),
                        ),
                        child: Text(
                          _reverse ? i18n.s.reverseOrder : i18n.s.forwardOrder,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: LiquidTokens.accentStrong(context),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      if (chapters.isEmpty)
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverToBoxAdapter(
            child: LiquidSolidCard(
              padding: const EdgeInsets.all(20),
              child: Center(
                child: Text(i18n.s.noChapters, style: TextStyle(color: LiquidTokens.muted(context))),
              ),
            ),
          ),
        )
      else
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverList.builder(
            itemCount: visibleCount,
            itemBuilder: (ctx, idx) {
              final ch = chapters[idx];
              final isFirst = idx == 0;
              final isLast = idx == visibleCount - 1;
              final isCurrent = resumeChapterId != null && ch.ncid == resumeChapterId;
              return Container(
                decoration: BoxDecoration(
                  color: isCurrent ? LiquidTokens.accentSoft(ctx) : LiquidTokens.solid(ctx),
                  borderRadius: BorderRadius.vertical(
                    top: isFirst ? const Radius.circular(LiquidTokens.radiusCard) : Radius.zero,
                    bottom: isLast ? const Radius.circular(LiquidTokens.radiusCard) : Radius.zero,
                  ),
                  border: Border(
                    left: BorderSide(color: LiquidTokens.separator(ctx)),
                    right: BorderSide(color: LiquidTokens.separator(ctx)),
                    top: isFirst ? BorderSide(color: LiquidTokens.separator(ctx)) : BorderSide.none,
                    bottom: BorderSide(color: LiquidTokens.separator(ctx), width: isLast ? 1.0 : 0.6),
                  ),
                ),
                child: CupertinoListTile(
                  title: Text(
                    i18n.td(ch.title),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w500,
                      color: isCurrent ? LiquidTokens.accentStrong(ctx) : LiquidTokens.ink(ctx),
                    ),
                  ),
                  subtitle: ch.createdAt.isNotEmpty
                      ? Text(
                          ch.createdAt,
                          style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(ctx)),
                        )
                      : null,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isCurrent) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: LiquidTokens.accentStrong(ctx),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            i18n.s.novelLastRead,
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: CupertinoColors.white,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      const CupertinoListTileChevron(),
                    ],
                  ),
                  onTap: () => _openReader(d, ch.ncid),
                ),
              );
            },
          ),
        ),
      if (hasMore)
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          sliver: SliverToBoxAdapter(
            child: LiquidSpringControl(
              onTap: () => setState(() => _showAllChapters = !_showAllChapters),
              child: Container(
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _showAllChapters ? LiquidTokens.solid(context) : LiquidTokens.accentSoft(context),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: _showAllChapters
                        ? LiquidTokens.separator(context)
                        : LiquidTokens.accentStrong(context).withValues(alpha: 0.25),
                  ),
                ),
                child: Text(
                  _showAllChapters
                      ? i18n.s.collapseChapters
                      : i18n.fmt(i18n.s.viewAllChaptersTpl, {'count': d.chapters.length}),
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: LiquidTokens.accentStrong(context),
                  ),
                ),
              ),
            ),
          ),
        ),
    ];
  }

  List<Widget> _buildCommentsSlivers(BuildContext context, NovelDetailModel d) {
    final i18n = ref.watch(appI18nProvider);
    final hasNext = _commentPage * _commentPageSize < _commentTotal;
    return [
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  i18n.fmt(i18n.s.allCommentsTpl, {'count': _commentTotal}),
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                ),
                GestureDetector(
                  onTap: () => _openPostComment(),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    decoration: BoxDecoration(
                      color: LiquidTokens.accentSoft(context),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      i18n.s.writeComment,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: LiquidTokens.accentStrong(context),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      if (_commentsLoading)
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(child: CupertinoActivityIndicator()),
          ),
        )
      else if (_comments.isEmpty)
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverToBoxAdapter(
            child: LiquidSolidCard(
              padding: const EdgeInsets.all(20),
              child: Center(
                child: Text(i18n.s.noComments, style: TextStyle(color: LiquidTokens.muted(context))),
              ),
            ),
          ),
        )
      else ...[
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverList.builder(
            itemCount: _comments.length,
            itemBuilder: (ctx, idx) => CommentCardTile(
              comment: _comments[idx],
              onReply: () => _openPostComment(replyTo: _comments[idx]),
            ),
          ),
        ),
        if (_commentPage > 1 || hasNext)
          SliverToBoxAdapter(
            child: LiquidPaginationBar(
              page: _commentPage,
              hasNext: hasNext,
              onPageChange: _loadCommentsPage,
            ),
          ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final showCovers = ref.watch(hybridControllerProvider.select((s) => s.settings.showCovers));
    final history = ref.watch(hybridControllerProvider.select((s) => s.history));
    HistoryRecord? historyMatch;
    for (final h in history) {
      if (h.albumId == _localShelfKey) {
        historyMatch = h;
        break;
      }
    }
    final d = _detail;
    final matchedPhotoId = historyMatch?.photoId ?? '';
    final resumeChapterIdx = (d != null && matchedPhotoId.isNotEmpty)
        ? d.chapters.indexWhere((c) => c.ncid == matchedPhotoId)
        : -1;
    final resumeChapter = (d != null && resumeChapterIdx >= 0) ? d.chapters[resumeChapterIdx] : null;
    final bottomInset = MediaQuery.of(context).padding.bottom;
    final orderedChapters = d == null
        ? const <NovelChapterMetaModel>[]
        : (_reverse ? d.chapters.reversed.toList() : d.chapters);
    final isFav = d?.isFavorite == true;

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: _loading
          ? const Center(child: CupertinoActivityIndicator(radius: 14))
          : d == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error ?? i18n.fmt(i18n.s.loadFailedTpl, {'msg': ''}), textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        CupertinoButton.filled(onPressed: _load, child: Text(i18n.s.retry)),
                      ],
                    ),
                  ),
                )
              : Stack(
                  children: [
                    CustomScrollView(
                      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                      slivers: [
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            16,
                            MediaQuery.of(context).padding.top + 12,
                            16,
                            14,
                          ),
                          sliver: SliverToBoxAdapter(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _buildHeroBanner(context, d, showCovers),
                                const SizedBox(height: 14),
                                LiquidSegmentedPill<_NovelDetailTab>(
                                  value: _activeTab,
                                  items: [
                                    (value: _NovelDetailTab.intro, label: i18n.s.tabIntro),
                                    (
                                      value: _NovelDetailTab.chapters,
                                      label: i18n.fmt(i18n.s.tabChaptersTpl, {'count': d.chapters.length}),
                                    ),
                                    (
                                      value: _NovelDetailTab.comments,
                                      label: i18n.fmt(i18n.s.tabCommentsTpl, {'count': _commentTotal}),
                                    ),
                                  ],
                                  onChanged: (t) => setState(() => _activeTab = t),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (_activeTab == _NovelDetailTab.intro)
                          ..._buildIntroSlivers(context, d)
                        else if (_activeTab == _NovelDetailTab.chapters)
                          ..._buildChaptersSlivers(
                            context,
                            d,
                            orderedChapters,
                            resumeChapterId: resumeChapter?.ncid,
                          )
                        else
                          ..._buildCommentsSlivers(context, d),
                        SliverToBoxAdapter(child: SizedBox(height: bottomInset + 108)),
                      ],
                    ),

                    // 底部悬浮液态玻璃操作栏（对齐漫画详情页）
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: bottomInset > 0 ? bottomInset + 6 : 14,
                      child: LiquidGlassSurface(
                        variant: LiquidGlassVariant.tinted,
                        borderRadius: 999,
                        padding: const EdgeInsets.all(6),
                        child: Row(
                          children: [
                            Expanded(
                              child: LiquidSpringControl(
                                onTap: d.chapters.isEmpty
                                    ? null
                                    : () => _openReader(d, resumeChapter?.ncid ?? d.chapters.first.ncid),
                                child: Opacity(
                                  opacity: d.chapters.isEmpty ? 0.5 : 1.0,
                                  child: Container(
                                    height: 46,
                                    padding: const EdgeInsets.symmetric(horizontal: 12),
                                    decoration: BoxDecoration(
                                      color: LiquidTokens.scene(context),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    alignment: Alignment.center,
                                    child: Row(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(CupertinoIcons.book_fill, size: 15, color: CupertinoColors.white),
                                        const SizedBox(width: 5),
                                        Flexible(
                                          child: Text(
                                            resumeChapter != null
                                                ? i18n.fmt(
                                                    i18n.s.novelContinueReadingChapterTpl,
                                                    {'chapter': resumeChapterIdx + 1},
                                                  )
                                                : i18n.s.startReading,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: CupertinoColors.white,
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            LiquidSpringControl(
                              onTap: _favBusy ? null : _toggleFavorite,
                              child: Container(
                                height: 46,
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                                decoration: BoxDecoration(
                                  color: LiquidTokens.solid(context),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: isFav
                                        ? CupertinoColors.systemRed.withValues(alpha: 0.45)
                                        : LiquidTokens.separator(context),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (_favBusy)
                                      const CupertinoActivityIndicator(radius: 7)
                                    else
                                      Icon(
                                        isFav ? CupertinoIcons.heart_fill : CupertinoIcons.heart,
                                        size: 16,
                                        color: isFav ? CupertinoColors.systemRed : LiquidTokens.muted(context),
                                      ),
                                    const SizedBox(width: 4),
                                    Text(
                                      isFav ? i18n.s.favorited : i18n.s.favorite,
                                      style: TextStyle(
                                        color: isFav ? CupertinoColors.systemRed : LiquidTokens.ink(context),
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Consumer(
                              builder: (dlCtx, dlRef, _) {
                                final offlineAlbums = dlRef.watch(
                                  hybridControllerProvider.select((s) => s.offlineAlbums),
                                );
                                final storageId = jmOfflineNovelAlbumId(d.id);
                                final grp = offlineAlbums
                                    .where((g) => g.albumId == storageId)
                                    .firstOrNull;
                                final active = grp?.hasActiveDownload == true;
                                final done = grp != null && grp.chapters.isNotEmpty && !active;
                                return LiquidSpringControl(
                                  onTap: d.chapters.isEmpty
                                      ? null
                                      : () => unawaited(_handleDownloadNovel(d)),
                                  child: Container(
                                    height: 46,
                                    width: 46,
                                    decoration: BoxDecoration(
                                      color: (done || active)
                                          ? LiquidTokens.accentSoft(dlCtx)
                                          : LiquidTokens.solid(dlCtx),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: (done || active)
                                            ? LiquidTokens.accentStrong(dlCtx).withValues(alpha: 0.45)
                                            : LiquidTokens.separator(dlCtx),
                                      ),
                                    ),
                                    alignment: Alignment.center,
                                    child: active
                                        ? Text(
                                            '${(grp!.activeProgress * 100).round()}%',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                              color: LiquidTokens.accentStrong(dlCtx),
                                            ),
                                          )
                                        : Icon(
                                            done
                                                ? CupertinoIcons.checkmark_alt_circle_fill
                                                : CupertinoIcons.arrow_down_to_line,
                                            size: 18,
                                            color: done
                                                ? LiquidTokens.accentStrong(dlCtx)
                                                : LiquidTokens.muted(dlCtx),
                                          ),
                                  ),
                                );
                              },
                            ),
                            const SizedBox(width: 6),
                            GestureDetector(
                              onLongPress: () => _openLocalShelfPicker(d),
                              child: LiquidSpringControl(
                                onTap: _localFavBusy ? null : () => _handleLocalFavTap(d),
                                child: Container(
                                  height: 46,
                                  padding: const EdgeInsets.symmetric(horizontal: 12),
                                  decoration: BoxDecoration(
                                    color: _localShelfIds.isNotEmpty
                                        ? const Color(0xFFF59E0B).withValues(alpha: 0.14)
                                        : LiquidTokens.solid(context),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: _localShelfIds.isNotEmpty
                                          ? const Color(0xFFF59E0B).withValues(alpha: 0.55)
                                          : LiquidTokens.separator(context),
                                    ),
                                  ),
                                  alignment: Alignment.center,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (_localFavBusy)
                                        const CupertinoActivityIndicator(radius: 7)
                                      else
                                        Icon(
                                          _localShelfIds.isNotEmpty ? CupertinoIcons.star_fill : CupertinoIcons.star,
                                          size: 16,
                                          color: _localShelfIds.isNotEmpty
                                              ? const Color(0xFFD97706)
                                              : LiquidTokens.muted(context),
                                        ),
                                      const SizedBox(width: 4),
                                      Text(
                                        _localShelfIds.length > 1
                                            ? i18n.fmt(i18n.s.localFavSavedCountTpl, {'count': _localShelfIds.length})
                                            : i18n.s.localFavBtn,
                                        style: TextStyle(
                                          color: _localShelfIds.isNotEmpty
                                              ? const Color(0xFFD97706)
                                              : LiquidTokens.ink(context),
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    if (_actionBanner != null)
                      Positioned(
                        left: 24,
                        right: 24,
                        bottom: (bottomInset > 0 ? bottomInset + 6 : 14) + 68,
                        child: IgnorePointer(
                          child: Center(
                            child: LiquidGlassSurface(
                              variant: LiquidGlassVariant.tinted,
                              onDarkScene: true,
                              borderRadius: 999,
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                              child: Text(
                                _actionBanner!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: CupertinoColors.white,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
    );
  }
}
