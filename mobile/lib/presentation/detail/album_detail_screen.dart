import 'dart:async';
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../explore/explore_screen.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/favorite_tags_widgets.dart';
import '../widgets/liquid_glass.dart';

enum _DetailTab { intro, chapters, comments }

class AlbumDetailScreen extends ConsumerStatefulWidget {
  final String albumId;
  final ComicDetail? initialDetail;
  final ComicSummary? initialSummary;
  const AlbumDetailScreen({
    super.key,
    required this.albumId,
    this.initialDetail,
    this.initialSummary,
  });

  @override
  ConsumerState<AlbumDetailScreen> createState() => _AlbumDetailScreenState();
}

class _AlbumDetailScreenState extends ConsumerState<AlbumDetailScreen> {
  ComicDetail? _detail;
  List<CommentItemModel> _comments = const [];
  bool _loading = true;
  bool _commentsLoading = false;
  int _commentsRequestSeq = 0;
  bool _favBusy = false;
  bool _localFavBusy = false;
  bool _trackBusy = false;
  bool _cloudTracked = false;
  bool _cloudTrackBusy = false;
  bool _isFavorite = false;
  List<String> _localShelfIds = const [];
  String? _actionBanner;
  Timer? _actionBannerTimer;
  bool _epReverse = false;
  bool _showAllChapters = false;
  bool _revealBlocked = false;
  int _commentPage = 1;
  _DetailTab _activeTab = _DetailTab.intro;
  String? _error;

  @override
  void initState() {
    super.initState();
    final pre = widget.initialDetail;
    if (pre != null) {
      _detail = pre;
      _isFavorite = pre.isFavorite;
      _loading = false;
      _commentsLoading = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ref.read(hybridControllerProvider.notifier).seedResolvedAlbumTags(pre.albumId, pre.tags);
        _loadCommentsPage(1);
        _loadLocalShelfStatus();
        _loadCloudTrackingStatus();
      });
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    }
  }

  @override
  void dispose() {
    _actionBannerTimer?.cancel();
    super.dispose();
  }

  void _showActionBanner(String text) {
    _actionBannerTimer?.cancel();
    if (!mounted) return;
    setState(() => _actionBanner = text);
    _actionBannerTimer = Timer(const Duration(milliseconds: 2000), () {
      if (mounted) setState(() => _actionBanner = null);
    });
  }

  String _formatAlbumCode(String albumId) {
    final normalized = albumId.trim();
    if (normalized.isEmpty) return '';
    return normalized.toUpperCase().startsWith('JM') ? normalized : 'JM$normalized';
  }

  Future<void> _copyAlbumId(String albumId) async {
    final code = _formatAlbumCode(albumId);
    if (code.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: code));
    unawaited(HapticFeedback.mediumImpact());
    if (!mounted) return;
    final i18n = ref.read(appI18nProvider);
    _showActionBanner(i18n.fmt(i18n.s.copiedAlbumIdTpl, {'id': code}));
  }

  Future<void> _loadLocalShelfStatus() async {
    try {
      final ids = await ref.read(hybridControllerProvider.notifier).listAlbumShelves(widget.albumId);
      if (mounted) setState(() => _localShelfIds = ids);
    } catch (_) {}
  }

  Future<void> _loadCloudTrackingStatus() async {
    final account = ref.read(hybridControllerProvider).account;
    if (!account.isLoggedIn) return;
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final isTracking = await src.getCloudTrackingStatus(widget.albumId);
      if (mounted) setState(() => _cloudTracked = isTracking);
    } catch (_) {}
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _commentsLoading = true;
      _error = null;
    });
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      // 优先独占带宽拉取主详情，评论延后至详情渲染完成后再请求
      final d = await src.getAlbumDetail(widget.albumId);
      if (mounted) {
        ref.read(hybridControllerProvider.notifier).seedResolvedAlbumTags(d.albumId, d.tags);
        setState(() {
          _detail = d;
          _isFavorite = d.isFavorite;
          _loading = false;
        });
        unawaited(_loadLocalShelfStatus());
        unawaited(_loadCloudTrackingStatus());
        unawaited(_loadCommentsPage(_commentPage));
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '$e';
          _loading = false;
          _commentsLoading = false;
        });
      }
    }
  }

  Future<void> _loadCommentsPage(int page) async {
    if (!mounted) return;
    final prevPage = _commentPage;
    final seq = ++_commentsRequestSeq;
    setState(() {
      _commentPage = page;
      _commentsLoading = true;
    });
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final c = await src.getComments(widget.albumId, page: page);
      if (mounted && seq == _commentsRequestSeq) {
        setState(() => _comments = c);
      }
    } catch (e) {
      if (mounted && seq == _commentsRequestSeq) {
        setState(() => _commentPage = prevPage);
        final i18n = ref.read(appI18nProvider);
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            content: Text(i18n.fmt(i18n.s.loadFailedTpl, {'msg': '$e'.replaceFirst('Exception: ', '')})),
            actions: [CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx))],
          ),
        );
      }
    } finally {
      if (mounted && seq == _commentsRequestSeq) setState(() => _commentsLoading = false);
    }
  }

  Future<String?> _pickCloudFolder(List<FavoriteFolder> folders, {String? title}) {
    final i18n = ref.read(appI18nProvider);
    return showCupertinoModalPopup<String>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(title ?? i18n.s.chooseCloudFolder),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx, '0'),
            child: Text(i18n.s.defaultCloudFolder),
          ),
          for (final f in folders)
            CupertinoActionSheetAction(
              onPressed: () => Navigator.pop(ctx, f.folderId),
              child: Text(i18n.td(f.name)),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          isDestructiveAction: true,
          onPressed: () => Navigator.pop(ctx),
          child: Text(i18n.s.cancel),
        ),
      ),
    );
  }

  Future<void> _toggleFavorite() async {
    if (_favBusy) return;
    final i18n = ref.read(appI18nProvider);
    final hybrid = ref.read(hybridControllerProvider);
    if (!hybrid.account.isLoggedIn) {
      final ok = await showAccountLoginSheet(context, ref);
      if (!ok) return;
    }

    setState(() => _favBusy = true);
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final favPage = await src.getFavorites(page: 1).catchError((_) => const FavoritePageResult());
      if (!mounted) return;

      if (_isFavorite) {
        if (favPage.folders.isNotEmpty) {
          final action = await showCupertinoModalPopup<String>(
            context: context,
            builder: (ctx) => CupertinoActionSheet(
              title: Text(i18n.s.manageCloudFav),
              actions: [
                CupertinoActionSheetAction(
                  onPressed: () => Navigator.pop(ctx, 'move'),
                  child: Text(i18n.s.moveToOtherCloudFolder),
                ),
                CupertinoActionSheetAction(
                  isDestructiveAction: true,
                  onPressed: () => Navigator.pop(ctx, 'remove'),
                  child: Text(i18n.s.removeFav),
                ),
              ],
              cancelButton: CupertinoActionSheetAction(
                onPressed: () => Navigator.pop(ctx),
                child: Text(i18n.s.close),
              ),
            ),
          );
          if (action == null) {
            if (mounted) setState(() => _favBusy = false);
            return;
          }
          if (action == 'move') {
            if (!mounted) return;
            final chosen = await _pickCloudFolder(favPage.folders, title: i18n.s.chooseTargetCloudFolder);
            if (chosen == null) {
              if (mounted) setState(() => _favBusy = false);
              return;
            }
            await src.manageFavoriteFolder(type: 'move', folderId: chosen, albumId: widget.albumId);
            if (mounted) setState(() => _isFavorite = true);
            return;
          }
        }
        await src.removeFavorite(widget.albumId);
        if (mounted) setState(() => _isFavorite = false);
      } else {
        var folderId = '0';
        if (favPage.folders.isNotEmpty && mounted) {
          final chosen = await _pickCloudFolder(favPage.folders);
          if (chosen == null) {
            if (mounted) setState(() => _favBusy = false);
            return;
          }
          folderId = chosen;
        }
        await src.addFavorite(widget.albumId, folderId: folderId);
        if (mounted) setState(() => _isFavorite = true);
      }
    } catch (e) {
      if (mounted) {
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: Text(i18n.s.favOpFailed),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx))],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _favBusy = false);
    }
  }

  Future<String?> _pickOfflineFolderForDownload() async {
    final i18n = ref.read(appI18nProvider);
    final folders = ref.read(hybridControllerProvider).offlineFolders;
    if (folders.isEmpty) return '';
    return showCupertinoModalPopup<String>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(i18n.s.chooseOfflineFolderTitle),
        message: Text(i18n.s.chooseOfflineFolderHint),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx, ''),
            child: Text(i18n.s.uncategorizedDefault),
          ),
          for (final f in folders)
            CupertinoActionSheetAction(
              onPressed: () => Navigator.pop(ctx, f.folderId),
              child: Text(f.name),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          isDestructiveAction: true,
          onPressed: () => Navigator.pop(ctx),
          child: Text(i18n.s.cancel),
        ),
      ),
    );
  }

  Future<void> _enqueueOfflineDownload(ComicDetail d, List<ComicEpisode> targets) async {
    if (targets.isEmpty) return;
    final i18n = ref.read(appI18nProvider);
    final folderId = await _pickOfflineFolderForDownload();
    if (folderId == null || !mounted) return;
    final ctrl = ref.read(hybridControllerProvider.notifier);
    final added = await ctrl.enqueueOfflineEpisodes(
      d,
      targets,
      folderId: folderId.isEmpty ? null : folderId,
    );
    if (!mounted) return;
    showCupertinoDialog(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(added > 0 ? i18n.s.queuedTitle : i18n.s.alreadyQueuedTitle),
        content: Text(
          added > 0
              ? i18n.fmt(i18n.s.queuedBodyTpl, {'count': added})
              : i18n.s.alreadyQueuedBody,
        ),
        actions: [
          CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx)),
        ],
      ),
    );
  }

  Future<void> _triggerServerDownload(String downloadType, {String packageMode = 'album'}) async {
    final i18n = ref.read(appI18nProvider);
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final taskId = await src.createServerDownload(
        widget.albumId,
        downloadType: downloadType,
        packageMode: packageMode,
      );
      if (mounted) {
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: Text(i18n.s.serverDlCreated),
            content: Text(
              taskId.isNotEmpty
                  ? i18n.fmt(i18n.s.serverDlCreatedBodyTpl, {'id': taskId})
                  : i18n.s.serverDlStartedBody,
            ),
            actions: [
              CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx)),
            ],
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: Text(i18n.s.serverDlCreateFailed),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [
              CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx)),
            ],
          ),
        );
      }
    }
  }

  Future<void> _handleLocalFavTap(ComicDetail d) async {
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
        albumId: d.albumId,
        title: d.title,
        author: d.authors.join(', '),
        coverUrl: d.coverUrl,
        tags: d.tags,
        defaultShelfName: i18n.s.defaultLocalFavShelfName,
      );
      if (mounted) {
        setState(() => _localShelfIds = res.shelfIds);
        if (res.added) {
          _showActionBanner(i18n.s.localFavAddedDetailHint);
        }
      }
    } catch (e) {
      if (mounted) {
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: Text(i18n.s.favOpFailed),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx))],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _localFavBusy = false);
    }
  }

  Future<void> _openLocalShelfPicker(ComicDetail d) async {
    final updated = await showLocalShelfPickerSheet(
      context: context,
      ref: ref,
      albumId: d.albumId,
      title: d.title,
      author: d.authors.join(', '),
      coverUrl: d.coverUrl,
      tags: d.tags,
      onShelfIdsChanged: (ids) {
        if (mounted) setState(() => _localShelfIds = ids);
      },
    );
    if (mounted && updated != null) {
      setState(() => _localShelfIds = updated);
    }
  }

  Future<void> _openChapterCachePicker(ComicDetail d) async {
    final i18n = ref.read(appI18nProvider);
    final picked = await showCupertinoModalPopup<ComicEpisode>(
      context: context,
      builder: (ctx) => ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
        child: LiquidGlassSurface(
          variant: LiquidGlassVariant.tinted,
          borderRadius: LiquidTokens.radiusSheet,
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
          child: SafeArea(
            top: false,
            child: SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.56,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: LiquidTokens.separator(ctx),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(i18n.s.selectCacheChapterTitle, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 12),
                  Expanded(
                    child: LiquidSolidCard(
                      padding: EdgeInsets.zero,
                      child: ListView.separated(
                        physics: const BouncingScrollPhysics(),
                        itemCount: d.episodes.length,
                        separatorBuilder: (_, __) => Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                        itemBuilder: (_, idx) {
                          final ep = d.episodes[idx];
                          return CupertinoListTile(
                            title: Text(
                              i18n.fmt(i18n.s.chapterLabelTpl, {'index': ep.index, 'name': i18n.td(ep.name)}).trim(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: const CupertinoListTileChevron(),
                            onTap: () => Navigator.pop(ctx, ep),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (picked != null) {
      await _enqueueOfflineDownload(d, [picked]);
    }
  }

  Future<void> _openDownloadSheet(ComicDetail d) async {
    final i18n = ref.read(appI18nProvider);
    final ctrl = ref.read(hybridControllerProvider.notifier);
    final src = ctrl.activeSource;
    final hasEpisodes = d.episodes.isNotEmpty;
    final supportsServer = src.supportsServerDownload;
    final tasks = ref
        .read(hybridControllerProvider)
        .offlineTasks
        .where((t) => t.albumId == d.albumId && t.status.isIncomplete)
        .toList();
    final activeTasks = tasks.where((t) => t.status.isActive).toList();
    final pausedOrFailed = tasks
        .where((t) => t.status == OfflineTaskStatus.paused || t.status == OfflineTaskStatus.failed)
        .toList();

    final statusSummary = activeTasks.isNotEmpty
        ? i18n.fmt(i18n.s.dlStatusActiveTpl, {'count': activeTasks.length})
        : pausedOrFailed.isNotEmpty
            ? i18n.fmt(i18n.s.dlStatusPausedTpl, {'count': pausedOrFailed.length})
            : (supportsServer
                ? i18n.s.dlStatusWithServer
                : i18n.s.dlStatusDirect);

    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(i18n.s.dlComicTitle),
        message: Text(statusSummary),
        actions: [
          if (activeTasks.isNotEmpty)
            CupertinoActionSheetAction(
              onPressed: () async {
                Navigator.pop(ctx);
                for (final t in activeTasks) {
                  await ctrl.pauseOfflineTask(t.taskId);
                }
              },
              child: Text(i18n.s.pausePhoneDl),
            ),
          if (pausedOrFailed.isNotEmpty)
            CupertinoActionSheetAction(
              onPressed: () async {
                Navigator.pop(ctx);
                for (final t in pausedOrFailed) {
                  await ctrl.resumeOfflineTask(t.taskId);
                }
              },
              child: Text(i18n.fmt(i18n.s.resumePhoneDlTpl, {'count': pausedOrFailed.length})),
            ),
          if (tasks.isNotEmpty)
            CupertinoActionSheetAction(
              isDestructiveAction: true,
              onPressed: () async {
                Navigator.pop(ctx);
                for (final t in tasks) {
                  await ctrl.cancelOfflineTask(t.taskId);
                }
              },
              child: Text(i18n.s.cancelIncompleteDl),
            ),
          if (hasEpisodes && d.episodes.length == 1)
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _enqueueOfflineDownload(d, [d.episodes.first]);
              },
              child: Text(i18n.s.downloadToPhone),
            ),
          if (hasEpisodes && d.episodes.length > 1) ...[
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _enqueueOfflineDownload(d, [d.episodes.first]);
              },
              child: Text(i18n.fmt(i18n.s.downloadFirstChTpl, {'index': d.episodes.first.index})),
            ),
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _openChapterCachePicker(d);
              },
              child: Text(i18n.s.selectChaptersToPhone),
            ),
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _enqueueOfflineDownload(d, d.episodes);
              },
              child: Text(i18n.fmt(i18n.s.downloadAllToPhoneTpl, {'count': d.episodes.length})),
            ),
          ],
          if (supportsServer) ...[
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _triggerServerDownload('folder');
              },
              child: Text(i18n.s.dlServerFolder),
            ),
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _triggerServerDownload('zip');
              },
              child: Text(i18n.s.dlServerZip),
            ),
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _triggerServerDownload('cbz');
              },
              child: Text(i18n.s.dlServerCbz),
            ),
            if (d.episodes.length > 1)
              CupertinoActionSheetAction(
                onPressed: () {
                  Navigator.pop(ctx);
                  _triggerServerDownload('cbz', packageMode: 'chapter');
                },
                child: Text(i18n.s.dlServerCbzByChapter),
              ),
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _triggerServerDownload('pdf');
              },
              child: Text(i18n.s.dlServerPdf),
            ),
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _triggerServerDownload('long_img');
              },
              child: Text(i18n.s.dlServerLongImg),
            ),
          ],
        ],
        cancelButton: CupertinoActionSheetAction(
          isDestructiveAction: true,
          onPressed: () => Navigator.pop(ctx),
          child: Text(i18n.s.cancel),
        ),
      ),
    );
  }

  Future<void> _openPostComment({CommentItemModel? replyTo}) async {
    final i18n = ref.read(appI18nProvider);
    final src = ref.read(hybridControllerProvider.notifier).activeSource;
    if (!src.supportsPostingComments) {
      showCupertinoDialog(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: Text(i18n.s.directCommentUnsupported),
          content: Text(i18n.s.directCommentUnsupportedMsg),
          actions: [CupertinoDialogAction(child: Text(i18n.s.gotIt), onPressed: () => Navigator.pop(ctx))],
        ),
      );
      return;
    }

    final ctrl = TextEditingController();
    var spoiler = false;
    var submitting = false;
    String? submitError;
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
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(i18n.s.containsSpoiler, style: const TextStyle(fontSize: 13)),
                    CupertinoSwitch(
                      value: spoiler,
                      onChanged: (v) => setDialogState(() => spoiler = v),
                    ),
                  ],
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
                        await src.postComment(
                          widget.albumId,
                          txt,
                          commentId: replyTo?.cid,
                          spoiler: spoiler,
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

  Future<void> _toggleTrack(ComicDetail d) async {
    if (_trackBusy) return;
    final i18n = ref.read(appI18nProvider);
    setState(() => _trackBusy = true);
    try {
      await ref.read(hybridControllerProvider.notifier).toggleTracked(d);
    } catch (e) {
      if (mounted) {
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: Text(i18n.s.trackOpFailed),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx))],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _trackBusy = false);
    }
  }

  Future<void> _toggleCloudTrack() async {
    if (_cloudTrackBusy) return;
    final i18n = ref.read(appI18nProvider);
    setState(() => _cloudTrackBusy = true);
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final next = await src.toggleCloudTracking(widget.albumId);
      if (mounted) {
        setState(() => _cloudTracked = next);
        _showActionBanner(next ? i18n.s.cloudTracking : i18n.s.cloudTrack);
      }
    } catch (e) {
      if (mounted) {
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: Text(i18n.s.trackOpFailed),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx))],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _cloudTrackBusy = false);
    }
  }

  Widget _buildPreviewScaffold(
    BuildContext context,
    ComicSummary summary,
    bool showCovers,
    AppI18n i18n,
  ) {
    final topPad = MediaQuery.of(context).padding.top + 12;
    return CustomScrollView(
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(16, topPad, 16, 20),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(26),
                  child: Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          LiquidTokens.lightSceneDeep,
                          LiquidTokens.lightScene,
                          Color(0xFF284852),
                        ],
                      ),
                    ),
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            LiquidGlassSurface(
                              variant: LiquidGlassVariant.clear,
                              onDarkScene: true,
                              borderRadius: 999,
                              padding: const EdgeInsets.all(8),
                              child: GestureDetector(
                                onTap: () => Navigator.of(context).pop(),
                                child: const Icon(
                                  CupertinoIcons.back,
                                  size: 18,
                                  color: CupertinoColors.white,
                                ),
                              ),
                            ),
                            const Spacer(),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: CupertinoColors.white.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                _formatAlbumCode(summary.albumId),
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: CupertinoColors.white,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (showCovers)
                              SizedBox(
                                width: 108,
                                height: 144,
                                child: ModernCoverImage(
                                  coverUrl: summary.coverUrl,
                                  fallbacks: summary.coverFallbacks,
                                  headers: summary.coverHeaders,
                                  borderRadius: 14,
                                ),
                              ),
                            if (showCovers) const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    i18n.td(summary.title),
                                    maxLines: 3,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w700,
                                      height: 1.28,
                                      color: CupertinoColors.white,
                                    ),
                                  ),
                                  if (summary.author.trim().isNotEmpty) ...[
                                    const SizedBox(height: 8),
                                    Text(
                                      i18n.td(summary.author),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: CupertinoColors.white.withValues(alpha: 0.8),
                                      ),
                                    ),
                                  ],
                                  if (summary.category.trim().isNotEmpty) ...[
                                    const SizedBox(height: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: CupertinoColors.white.withValues(alpha: 0.16),
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        i18n.td(summary.category),
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: CupertinoColors.white,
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
                ),
                const SizedBox(height: 18),
                if (summary.tags.isNotEmpty) ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: summary.tags.take(10).map((tag) {
                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: LiquidTokens.accentSoft(context),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '#${i18n.td(tag)}',
                          style: TextStyle(
                            fontSize: 12,
                            color: LiquidTokens.accentStrong(context),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 18),
                ],
                const LiquidSolidCard(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Center(child: CupertinoActivityIndicator(radius: 12)),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildHeroBanner(BuildContext context, ComicDetail d, bool showCovers, bool isTracked) {
    final i18n = ref.watch(appI18nProvider);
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
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (ref.watch(hybridControllerProvider.select((s) => s.account.isLoggedIn))) ...[
                          LiquidSpringControl(
                            onTap: _cloudTrackBusy ? null : _toggleCloudTrack,
                            child: LiquidGlassSurface(
                              variant: LiquidGlassVariant.clear,
                              onDarkScene: true,
                              borderRadius: 999,
                              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _cloudTracked ? CupertinoIcons.cloud_fill : CupertinoIcons.cloud,
                                    size: 15,
                                    color: _cloudTracked ? LiquidTokens.lightIce : CupertinoColors.white,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    _cloudTracked ? i18n.s.cloudTracking : i18n.s.cloudTrack,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: _cloudTracked ? LiquidTokens.lightIce : CupertinoColors.white,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        LiquidSpringControl(
                          onTap: _trackBusy ? null : () => _toggleTrack(d),
                          child: LiquidGlassSurface(
                            variant: LiquidGlassVariant.clear,
                            onDarkScene: true,
                            borderRadius: 999,
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  isTracked ? CupertinoIcons.bell_fill : CupertinoIcons.bell,
                                  size: 15,
                                  color: isTracked ? LiquidTokens.lightIce : CupertinoColors.white,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  isTracked ? i18n.s.tracking : i18n.s.track,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: isTracked ? LiquidTokens.lightIce : CupertinoColors.white,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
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
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onLongPress: () => _copyAlbumId(
                              d.albumId.isNotEmpty ? d.albumId : widget.albumId,
                            ),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                              decoration: BoxDecoration(
                                color: CupertinoColors.white.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                _formatAlbumCode(d.albumId.isNotEmpty ? d.albumId : widget.albumId),
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: LiquidTokens.lightIce,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            i18n.td(d.title),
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
                              i18n.fmt(i18n.s.viewsCountTpl, {'count': d.views}),
                              i18n.fmt(i18n.s.likesCountTpl, {'count': d.likes}),
                              if (d.pageCount > 0) i18n.fmt(i18n.s.pagesUnitTpl, {'count': d.pageCount}),
                              if (d.pubDate.isNotEmpty && d.pubDate != '0')
                                i18n.fmt(i18n.s.pubDateTpl, {'date': d.pubDate}),
                            ].join(' · '),
                            style: TextStyle(
                              fontSize: 12,
                              color: CupertinoColors.white.withValues(alpha: 0.78),
                            ),
                          ),
                          if (d.authors.isNotEmpty || d.works.isNotEmpty || d.actors.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final a in d.authors)
                                  GestureDetector(
                                    onTap: () => Navigator.of(context).push(
                                      CupertinoPageRoute(
                                        builder: (_) => ExploreScreen(
                                          initialQuery: a,
                                          initialSearchType: 'all',
                                        ),
                                      ),
                                    ),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: LiquidTokens.lightIce.withValues(alpha: 0.22),
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        i18n.fmt(i18n.s.authorBadgeTpl, {'name': i18n.td(a)}),
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: LiquidTokens.lightSaltMist,
                                        ),
                                      ),
                                    ),
                                  ),
                                for (final w in d.works)
                                  GestureDetector(
                                    onTap: () => Navigator.of(context).push(
                                      CupertinoPageRoute(
                                        builder: (_) => ExploreScreen(
                                          initialQuery: w,
                                          initialSearchType: 'all',
                                        ),
                                      ),
                                    ),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: const Color(0x3393C5FD),
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        i18n.fmt(i18n.s.workBadgeTpl, {'name': i18n.td(w)}),
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: CupertinoColors.white,
                                        ),
                                      ),
                                    ),
                                  ),
                                for (final act in d.actors)
                                  GestureDetector(
                                    onTap: () => Navigator.of(context).push(
                                      CupertinoPageRoute(
                                        builder: (_) => ExploreScreen(
                                          initialQuery: act,
                                          initialSearchType: 'all',
                                        ),
                                      ),
                                    ),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: const Color(0x33F4A2A6),
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        i18n.fmt(i18n.s.actorBadgeTpl, {'name': i18n.td(act)}),
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: CupertinoColors.white,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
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

  List<Widget> _buildIntroSlivers(BuildContext context, ComicDetail d) {
    final i18n = ref.watch(appI18nProvider);
    final account = ref.watch(hybridControllerProvider.select((s) => s.account));
    final cloudTags = ref.watch(hybridControllerProvider.select((s) => s.cloudFavoriteTags));
    final localTags = ref.watch(hybridControllerProvider.select((s) => s.settings.localFavoriteTags));

    void openSearchForTag(String tag) {
      Navigator.of(context).push(
        CupertinoPageRoute(
          builder: (_) => ExploreScreen(
            initialQuery: tag,
            initialSearchType: 'all',
          ),
        ),
      );
    }

    Future<void> openTagPicker() async {
      if (d.tags.isEmpty) return;
      if (d.tags.length == 1) {
        await handleCollectTagAction(context, ref, d.tags.first, onSearchTag: openSearchForTag);
        return;
      }
      final picked = await showAdaptiveSheet<String>(
        context: context,
        maxWidth: 480,
        builder: (ctx) {
          final isDialog = isAdaptiveDialogPresentation(ctx);
          final inner = SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(18, isDialog ? 16 : 12, 18, isDialog ? 18 : 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!isDialog) ...[
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: LiquidTokens.separator(ctx),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  Text(i18n.s.tagsCollectTag, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final t in d.tags)
                        MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () => Navigator.pop(ctx, t),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                              decoration: BoxDecoration(
                                color: (localTags.any((l) => isTagMatched(l, t, i18n)) ||
                                        (account.isLoggedIn && cloudTags.any((c) => isTagMatched(c.tag, t, i18n))))
                                    ? LiquidTokens.accentSoft(ctx)
                                    : LiquidTokens.solid(ctx),
                                borderRadius: BorderRadius.circular(isDialog ? 8 : 999),
                                border: Border.all(color: LiquidTokens.separator(ctx)),
                              ),
                              child: Text('#${i18n.td(t)}', style: const TextStyle(fontSize: 13)),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          );
          if (isDialog) return inner;
          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.80),
            child: ClipRRect(
              borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
              child: LiquidGlassSurface(
                variant: LiquidGlassVariant.tinted,
                borderRadius: LiquidTokens.radiusSheet,
                child: inner,
              ),
            ),
          );
        },
      );
      if (picked != null && context.mounted) {
        await handleCollectTagAction(context, ref, picked, onSearchTag: openSearchForTag);
      }
    }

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
                    for (final t in d.tags)
                      GestureDetector(
                        onTap: () => openSearchForTag(t),
                        onLongPress: () => handleCollectTagAction(context, ref, t, onSearchTag: openSearchForTag),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: (localTags.any((l) => isTagMatched(l, t, i18n)) ||
                                    (account.isLoggedIn && cloudTags.any((c) => isTagMatched(c.tag, t, i18n))))
                                ? LiquidTokens.accentSoft(context)
                                : LiquidTokens.solid(context),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: LiquidTokens.separator(context)),
                          ),
                          child: Text(
                            '#${i18n.td(t)}',
                            style: TextStyle(
                              fontSize: 12,
                              color: (localTags.any((l) => isTagMatched(l, t, i18n)) ||
                                      (account.isLoggedIn && cloudTags.any((c) => isTagMatched(c.tag, t, i18n))))
                                  ? LiquidTokens.accentStrong(context)
                                  : null,
                            ),
                          ),
                        ),
                      ),
                    GestureDetector(
                      onTap: openTagPicker,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: LiquidTokens.accentSoft(context),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: LiquidTokens.accent(context).withValues(alpha: 0.35)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(CupertinoIcons.bookmark_fill, size: 12, color: LiquidTokens.accentStrong(context)),
                            const SizedBox(width: 4),
                            Text(
                              i18n.s.tagsCollectTag,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: LiquidTokens.accentStrong(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (d.authors.isNotEmpty || d.tags.isNotEmpty)
                      GestureDetector(
                        onTap: () => _openQuickBlockSheet(d),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: CupertinoColors.destructiveRed.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: CupertinoColors.destructiveRed.withValues(alpha: 0.35)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(CupertinoIcons.nosign, size: 12, color: CupertinoColors.destructiveRed),
                              const SizedBox(width: 4),
                              Text(
                                i18n.s.albumQuickBlock,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: CupertinoColors.destructiveRed,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
              ] else if (d.authors.isNotEmpty) ...[
                GestureDetector(
                  onTap: () => _openQuickBlockSheet(d),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: CupertinoColors.destructiveRed.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: CupertinoColors.destructiveRed.withValues(alpha: 0.35)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(CupertinoIcons.nosign, size: 12, color: CupertinoColors.destructiveRed),
                        const SizedBox(width: 4),
                        Text(
                          i18n.s.albumQuickBlock,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: CupertinoColors.destructiveRed,
                          ),
                        ),
                      ],
                    ),
                  ),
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
                    Builder(
                      builder: (ctx) {
                        final introMeta = <String>[
                          if (d.episodes.length == 1 && d.pageCount > 0)
                            i18n.fmt(i18n.s.singleChapterMetaTpl, {'pages': d.pageCount}),
                          if (d.episodes.length > 1 && d.pageCount > 0)
                            i18n.fmt(i18n.s.multiChapterMetaTpl, {'count': d.episodes.length, 'pages': d.pageCount}),
                          if (d.pubDate.isNotEmpty && d.pubDate != '0')
                            i18n.fmt(i18n.s.pubTimeTpl, {'date': d.pubDate}),
                          if (d.updateDate.isNotEmpty && d.updateDate != '0')
                            i18n.fmt(i18n.s.updateTimeTpl, {'date': d.updateDate}),
                        ];
                        if (introMeta.isEmpty) return const SizedBox.shrink();
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(height: 12),
                            Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                            const SizedBox(height: 10),
                            Text(
                              introMeta.join('   ·   '),
                              style: TextStyle(fontSize: 12, color: LiquidTokens.muted(ctx)),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
              ...(() {
                final blockedTags = ref.watch(hybridControllerProvider.select((s) => s.settings.blockedTags));
                final visibleRelated = filterBlockedComics(d.related, blockedTags).take(12).toList();
                if (visibleRelated.isEmpty) return const <Widget>[];
                return [
                  const SizedBox(height: 22),
                  Text(i18n.s.relatedComics, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 228,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      itemCount: visibleRelated.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 12),
                      itemBuilder: (ctx, i) {
                        final rel = visibleRelated[i];
                        return SizedBox(
                          width: 136,
                          child: ModernComicCard(
                            album: rel,
                            onTap: () => openAlbumDetailScreen(context, rel.albumId, initialSummary: rel),
                          ),
                        );
                      },
                    ),
                  ),
                ];
              })(),
            ],
          ),
        ),
      ),
    ];
  }

  List<Widget> _buildChaptersSlivers(
    BuildContext context,
    ComicDetail d,
    List<ComicEpisode> episodes,
    HistoryRecord? historyMatch,
    Set<String> cachedPhotoIds,
    Map<String, OfflineDownloadTask> taskByPhotoId,
  ) {
    final i18n = ref.watch(appI18nProvider);
    const previewLimit = 20;
    final hasMore = episodes.length > previewLimit;
    final visibleCount = (!hasMore || _showAllChapters) ? episodes.length : previewLimit;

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
                  d.episodes.length == 1 && d.pageCount > 0
                      ? i18n.fmt(i18n.s.singleChapterCountTpl, {'pages': d.pageCount})
                      : i18n.fmt(i18n.s.totalChaptersTpl, {'count': d.episodes.length}),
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
                      onTap: () => setState(() => _epReverse = !_epReverse),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                        decoration: BoxDecoration(
                          color: LiquidTokens.solid(context),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: LiquidTokens.separator(context)),
                        ),
                        child: Text(
                          _epReverse ? i18n.s.reverseOrder : i18n.s.forwardOrder,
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
      if (episodes.isEmpty)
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
              final ep = episodes[idx];
              final isFirst = idx == 0;
              final isLast = idx == visibleCount - 1;
              final isCurrent = historyMatch?.photoId == ep.photoId;
              final isCached = cachedPhotoIds.contains(ep.photoId);
              final epTask = taskByPhotoId[ep.photoId];
              String? statusBadge;
              if (epTask != null && epTask.status.isIncomplete) {
                statusBadge = switch (epTask.status) {
                  OfflineTaskStatus.running => epTask.totalPages > 0
                      ? i18n.fmt(i18n.s.pagesProgressTpl, {'done': epTask.completedPages, 'total': epTask.totalPages})
                      : i18n.s.downloading,
                  OfflineTaskStatus.queued => i18n.s.queued,
                  OfflineTaskStatus.paused => i18n.s.paused,
                  OfflineTaskStatus.failed => i18n.s.failed,
                  _ => null,
                };
              } else if (isCached) {
                statusBadge = i18n.s.offlineCached;
              }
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
                    i18n.fmt(i18n.s.chapterLabelTpl, {'index': ep.index, 'name': i18n.td(ep.name)}).trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w500,
                      color: isCurrent ? LiquidTokens.accentStrong(ctx) : LiquidTokens.ink(ctx),
                    ),
                  ),
                  subtitle: d.episodes.length == 1 && d.pageCount > 0
                      ? Text(
                          i18n.fmt(i18n.s.singleChapterPageMetaTpl, {'pages': d.pageCount}),
                          style: TextStyle(
                            fontSize: 12,
                            color: LiquidTokens.muted(ctx),
                          ),
                        )
                      : null,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (statusBadge != null)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: isCached && epTask == null
                                  ? LiquidTokens.accentSoft(ctx)
                                  : LiquidTokens.elevated(ctx),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              statusBadge,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: epTask?.status == OfflineTaskStatus.failed
                                    ? CupertinoColors.systemRed
                                    : LiquidTokens.accentStrong(ctx),
                              ),
                            ),
                          ),
                        ),
                      if (isCurrent)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: Text(
                            i18n.s.lastRead,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: LiquidTokens.accentStrong(ctx),
                            ),
                          ),
                        ),
                      const CupertinoListTileChevron(),
                    ],
                  ),
                  onTap: () => openReaderScreen(
                    context,
                    albumId: d.albumId,
                    photoId: ep.photoId,
                    title: d.title,
                    coverUrl: d.coverUrl,
                    episodes: d.episodes,
                  ),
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
                    color: _showAllChapters ? LiquidTokens.separator(context) : LiquidTokens.accentStrong(context).withValues(alpha: 0.25),
                  ),
                ),
                child: Text(
                  _showAllChapters
                      ? i18n.s.collapseChapters
                      : i18n.fmt(i18n.s.viewAllChaptersTpl, {'count': d.episodes.length}),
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

  List<Widget> _buildCommentsSlivers(BuildContext context, ComicDetail d) {
    final i18n = ref.watch(appI18nProvider);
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
                  i18n.fmt(i18n.s.allCommentsTpl, {'count': d.commentCount}),
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                ),
                GestureDetector(
                  onTap: _openPostComment,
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
        SliverToBoxAdapter(
          child: LiquidPaginationBar(
            page: _commentPage,
            hasNext: _comments.length >= 10,
            onPageChange: _loadCommentsPage,
          ),
        ),
      ],
    ];
  }

  String? _findMatchingBlockRule(List<String> blockedTags, String term, BlockRuleScope scope, AppI18n i18n) {
    return findMatchingBlockRule(blockedTags, term, scope);
  }

  Future<void> _openQuickBlockSheet(ComicDetail d) async {
    await showAdaptiveSheet<void>(
      context: context,
      maxWidth: 480,
      builder: (ctx) => Consumer(
        builder: (ctx, ref, _) {
          final i18n = ref.watch(appI18nProvider);
          final blockedTags = ref.watch(hybridControllerProvider.select((s) => s.settings.blockedTags));
          final ctrl = ref.read(hybridControllerProvider.notifier);

          Future<void> toggleItem(String term, BlockRuleScope scope) async {
            final existing = _findMatchingBlockRule(blockedTags, term, scope, i18n);
            if (existing != null) {
              await ctrl.removeBlockedTag(existing);
              _showActionBanner(i18n.fmt(i18n.s.tagsBlockRemovedTpl, {'rule': existing}));
            } else {
              final rule = formatScopedBlockRule(term, scope: scope);
              if (rule.isEmpty) return;
              await ctrl.addBlockedTag(rule);
              _showActionBanner(i18n.fmt(i18n.s.tagsBlockAddedTpl, {'rule': rule}));
            }
          }

          final isDialog = isAdaptiveDialogPresentation(ctx);
          final inner = SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(18, isDialog ? 16 : 12, 18, isDialog ? 20 : 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!isDialog) ...[
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: LiquidTokens.separator(ctx),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  Text(i18n.s.albumQuickBlockTitle, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                  if (d.authors.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      i18n.s.albumQuickBlockAuthors,
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: LiquidTokens.muted(ctx)),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final a in d.authors)
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () => toggleItem(a, BlockRuleScope.author),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                decoration: BoxDecoration(
                                  color: _findMatchingBlockRule(blockedTags, a, BlockRuleScope.author, i18n) != null
                                      ? CupertinoColors.destructiveRed.withValues(alpha: 0.14)
                                      : LiquidTokens.solid(ctx),
                                  borderRadius: BorderRadius.circular(isDialog ? 8 : 999),
                                  border: Border.all(
                                    color: _findMatchingBlockRule(blockedTags, a, BlockRuleScope.author, i18n) != null
                                        ? CupertinoColors.destructiveRed
                                        : LiquidTokens.separator(ctx),
                                  ),
                                ),
                                child: Text(i18n.td(a), style: const TextStyle(fontSize: 12.5)),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                  if (d.tags.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(
                      i18n.s.albumQuickBlockTags,
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: LiquidTokens.muted(ctx)),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final tag in d.tags)
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () => toggleItem(tag, BlockRuleScope.tag),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                decoration: BoxDecoration(
                                  color: _findMatchingBlockRule(blockedTags, tag, BlockRuleScope.tag, i18n) != null
                                      ? CupertinoColors.destructiveRed.withValues(alpha: 0.14)
                                      : LiquidTokens.solid(ctx),
                                  borderRadius: BorderRadius.circular(isDialog ? 8 : 999),
                                  border: Border.all(
                                    color: _findMatchingBlockRule(blockedTags, tag, BlockRuleScope.tag, i18n) != null
                                        ? CupertinoColors.destructiveRed
                                        : LiquidTokens.separator(ctx),
                                  ),
                                ),
                                child: Text('#${i18n.td(tag)}', style: const TextStyle(fontSize: 12.5)),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          );
          if (isDialog) return inner;
          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.80),
            child: ClipRRect(
              borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
              child: LiquidGlassSurface(
                variant: LiquidGlassVariant.tinted,
                borderRadius: LiquidTokens.radiusSheet,
                child: inner,
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final d = _detail;
    final blockedTags = ref.watch(hybridControllerProvider.select((s) => s.settings.blockedTags));
    final blockedMatch = d != null ? matchBlockedDetail(d, blockedTags) : null;
    final isBlockedCollapsed = blockedMatch != null && !_revealBlocked;
    final history = ref.watch(hybridControllerProvider.select((s) => s.history));
    final showCovers = ref.watch(hybridControllerProvider.select((s) => s.settings.showCovers));
    final isLoggedIn = ref.watch(hybridControllerProvider.select((s) => s.account.isLoggedIn));
    final isTracked = ref.watch(
      hybridControllerProvider.select((s) => s.tracked.any((t) => t.albumId == widget.albumId)),
    );
    final offlineTasks = ref.watch(hybridControllerProvider.select((s) => s.offlineTasks));
    final offlineAlbums = ref.watch(hybridControllerProvider.select((s) => s.offlineAlbums));

    final albumTasks = offlineTasks.where((t) => t.albumId == widget.albumId).toList();
    final taskByPhotoId = <String, OfflineDownloadTask>{
      for (final t in albumTasks) t.photoId: t,
    };
    final activeAlbumTasks = albumTasks.where((t) => t.status.isActive).toList();
    OfflineDownloadTask? runningTask;
    for (final t in activeAlbumTasks) {
      if (t.status == OfflineTaskStatus.running) {
        runningTask = t;
        break;
      }
    }
    final hasPausedOrFailed = albumTasks.any(
      (t) => t.status == OfflineTaskStatus.paused || t.status == OfflineTaskStatus.failed,
    );
    OfflineAlbumGroup? offlineGroup;
    for (final g in offlineAlbums) {
      if (g.albumId == widget.albumId) {
        offlineGroup = g;
        break;
      }
    }
    final cachedPhotoIds = {
      for (final ch in (offlineGroup?.chapters ?? const <OfflineChapterMeta>[])) ch.photoId,
    };

    String downloadButtonLabel = i18n.s.downloadBtn;
    if (activeAlbumTasks.isNotEmpty) {
      if (activeAlbumTasks.length > 1) {
        final completedInBatch = albumTasks
            .where((t) => t.status == OfflineTaskStatus.completed)
            .length;
        final totalInBatch = completedInBatch + activeAlbumTasks.length;
        downloadButtonLabel = runningTask != null && runningTask.totalPages > 0
            ? '${runningTask.completedPages}/${runningTask.totalPages}'
            : i18n.fmt(i18n.s.chaptersDoneBatchTpl, {'done': completedInBatch, 'total': totalInBatch});
      } else if (runningTask != null && runningTask.totalPages > 0) {
        downloadButtonLabel = i18n.fmt(i18n.s.pagesProgressTpl, {
          'done': runningTask.completedPages,
          'total': runningTask.totalPages,
        });
      } else {
        downloadButtonLabel = i18n.s.queued;
      }
    } else if (hasPausedOrFailed) {
      downloadButtonLabel = i18n.s.paused;
    } else if (cachedPhotoIds.isNotEmpty) {
      downloadButtonLabel = i18n.s.offlineCached;
    }

    HistoryRecord? historyMatch;
    for (final h in history) {
      if (h.albumId == widget.albumId) {
        historyMatch = h;
        break;
      }
    }
    final episodes = d == null
        ? const <ComicEpisode>[]
        : (_epReverse ? d.episodes.reversed.toList() : d.episodes);
    final bottomInset = MediaQuery.of(context).padding.bottom;

    if (d != null && !_loading && isDesktopLayout(context)) {
      return _buildDesktopDetailPage(
        context: context,
        d: d,
        i18n: i18n,
        showCovers: showCovers,
        isLoggedIn: isLoggedIn,
        isTracked: isTracked,
        isBlockedCollapsed: isBlockedCollapsed,
        blockedMatch: blockedMatch,
        blockedTags: blockedTags,
        episodes: episodes,
        historyMatch: historyMatch,
        cachedPhotoIds: cachedPhotoIds,
        taskByPhotoId: taskByPhotoId,
        activeAlbumTasks: activeAlbumTasks,
        downloadButtonLabel: downloadButtonLabel,
      );
    }

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: _loading
          ? (widget.initialSummary != null
              ? _buildPreviewScaffold(context, widget.initialSummary!, showCovers, i18n)
              : const Center(child: CupertinoActivityIndicator(radius: 14)))
          : d == null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(i18n.fmt(i18n.s.loadFailedTpl, {'msg': _error ?? ''})),
                      const SizedBox(height: 12),
                      CupertinoButton.filled(onPressed: _load, child: Text(i18n.s.retry)),
                    ],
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
                                _buildHeroBanner(context, d, showCovers, isTracked),
                                const SizedBox(height: 14),
                                if (isBlockedCollapsed) ...[
                                  LiquidSolidCard(
                                    padding: const EdgeInsets.all(16),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            const Icon(CupertinoIcons.nosign, size: 18, color: CupertinoColors.destructiveRed),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                i18n.fmt(i18n.s.albumBlockedBannerTitleTpl, {'rule': blockedMatch.raw}),
                                                style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          i18n.s.albumBlockedBannerDesc,
                                          style: TextStyle(fontSize: 12.5, color: LiquidTokens.muted(context)),
                                        ),
                                        const SizedBox(height: 12),
                                        Row(
                                          children: [
                                            CupertinoButton(
                                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                                              color: LiquidTokens.elevated(context),
                                              borderRadius: BorderRadius.circular(999),
                                              onPressed: () => Navigator.of(context).pop(),
                                              child: Text(i18n.s.back, style: TextStyle(fontSize: 13, color: LiquidTokens.ink(context))),
                                            ),
                                            const SizedBox(width: 8),
                                            CupertinoButton(
                                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                                              color: LiquidTokens.scene(context),
                                              borderRadius: BorderRadius.circular(999),
                                              onPressed: () => setState(() => _revealBlocked = true),
                                              child: Text(
                                                i18n.s.albumBlockedReveal,
                                                style: const TextStyle(fontSize: 13, color: CupertinoColors.white),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ] else
                                  LiquidSegmentedPill<_DetailTab>(
                                    value: _activeTab,
                                    items: [
                                      (value: _DetailTab.intro, label: i18n.s.tabIntro),
                                      (value: _DetailTab.chapters, label: i18n.fmt(i18n.s.tabChaptersTpl, {'count': d.episodes.length})),
                                      (value: _DetailTab.comments, label: i18n.fmt(i18n.s.tabCommentsTpl, {'count': d.commentCount})),
                                    ],
                                    onChanged: (t) => setState(() => _activeTab = t),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        if (!isBlockedCollapsed) ...[
                          if (_activeTab == _DetailTab.intro)
                            ..._buildIntroSlivers(context, d)
                          else if (_activeTab == _DetailTab.chapters)
                            ..._buildChaptersSlivers(
                              context,
                              d,
                              episodes,
                              historyMatch,
                              cachedPhotoIds,
                              taskByPhotoId,
                            )
                          else
                            ..._buildCommentsSlivers(context, d),
                        ],
                        SliverToBoxAdapter(child: SizedBox(height: bottomInset + 108)),
                      ],
                    ),
                    // Floating Liquid Glass Action Dock at bottom
                    if (!isBlockedCollapsed)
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
                                onTap: d.episodes.isEmpty
                                    ? null
                                    : () async {
                                        await openReaderScreen(
                                          context,
                                          albumId: d.albumId,
                                          photoId: historyMatch?.photoId ?? d.episodes.first.photoId,
                                          title: d.title,
                                          coverUrl: d.coverUrl,
                                          initialPage: historyMatch?.pageIndex ?? 0,
                                          episodes: d.episodes,
                                        );
                                        if (mounted) _loadLocalShelfStatus();
                                      },
                                child: Opacity(
                                  opacity: d.episodes.isEmpty ? 0.5 : 1.0,
                                  child: Container(
                                    height: 46,
                                    padding: const EdgeInsets.symmetric(horizontal: 11),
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
                                            historyMatch != null
                                                ? i18n.fmt(i18n.s.continueReadingPageTpl, {'page': historyMatch.pageIndex + 1})
                                                : (d.episodes.length == 1 && d.pageCount > 0
                                                    ? i18n.fmt(i18n.s.startReadingPagesTpl, {'pages': d.pageCount})
                                                    : i18n.s.startReading),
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
                            if (isLoggedIn) ...[
                              const SizedBox(width: 5),
                              LiquidSpringControl(
                                onTap: _favBusy ? null : _toggleFavorite,
                                child: Container(
                                  height: 46,
                                  padding: const EdgeInsets.symmetric(horizontal: 10),
                                  decoration: BoxDecoration(
                                    color: LiquidTokens.solid(context),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: _isFavorite
                                          ? CupertinoColors.systemRed.withValues(alpha: 0.45)
                                          : LiquidTokens.separator(context),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        _isFavorite ? CupertinoIcons.heart_fill : CupertinoIcons.heart,
                                        size: 16,
                                        color: _isFavorite
                                            ? CupertinoColors.systemRed
                                            : LiquidTokens.muted(context),
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        _isFavorite ? i18n.s.favorited : i18n.s.favorite,
                                        style: TextStyle(
                                          color: _isFavorite
                                              ? CupertinoColors.systemRed
                                              : LiquidTokens.ink(context),
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(width: 5),
                            GestureDetector(
                              onLongPress: () => _openLocalShelfPicker(d),
                              child: LiquidSpringControl(
                                onTap: _localFavBusy ? null : () => _handleLocalFavTap(d),
                                child: Container(
                                  height: 46,
                                  padding: const EdgeInsets.symmetric(horizontal: 10),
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
                            const SizedBox(width: 5),
                            LiquidSpringControl(
                              onTap: () => _openDownloadSheet(d),
                              child: Container(
                                height: 46,
                                padding: const EdgeInsets.symmetric(horizontal: 10),
                                decoration: BoxDecoration(
                                  color: LiquidTokens.solid(context),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(color: LiquidTokens.separator(context)),
                                ),
                                alignment: Alignment.center,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (activeAlbumTasks.isNotEmpty)
                                      const CupertinoActivityIndicator(radius: 7)
                                    else
                                      Icon(
                                        cachedPhotoIds.isNotEmpty
                                            ? CupertinoIcons.checkmark_circle_fill
                                            : CupertinoIcons.arrow_down_to_line,
                                        size: 16,
                                        color: LiquidTokens.accentStrong(context),
                                      ),
                                    const SizedBox(width: 4),
                                    Text(
                                      downloadButtonLabel,
                                      style: TextStyle(
                                        color: LiquidTokens.accentStrong(context),
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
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

  Widget _buildDesktopDetailPage({
    required BuildContext context,
    required ComicDetail d,
    required AppI18n i18n,
    required bool showCovers,
    required bool isLoggedIn,
    required bool isTracked,
    required bool isBlockedCollapsed,
    required ParsedBlockRule? blockedMatch,
    required List<String> blockedTags,
    required List<ComicEpisode> episodes,
    required HistoryRecord? historyMatch,
    required Set<String> cachedPhotoIds,
    required Map<String, OfflineDownloadTask> taskByPhotoId,
    required List<OfflineDownloadTask> activeAlbumTasks,
    required String downloadButtonLabel,
  }) {
    final account = ref.watch(hybridControllerProvider.select((s) => s.account));
    final cloudTags = ref.watch(hybridControllerProvider.select((s) => s.cloudFavoriteTags));
    final localTags = ref.watch(hybridControllerProvider.select((s) => s.settings.localFavoriteTags));
    final visibleRelated = filterBlockedComics(d.related, blockedTags).take(12).toList();
    final albumCode = _formatAlbumCode(d.albumId.isNotEmpty ? d.albumId : widget.albumId);

    void openSearchQuery(String q) {
      Navigator.of(context).push(
        CupertinoPageRoute(
          builder: (_) => ExploreScreen(initialQuery: q, initialSearchType: 'all'),
        ),
      );
    }

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: Stack(
        children: [
          CustomScrollView(
            physics: const ClampingScrollPhysics(),
            slivers: [
              DesktopSliverContentFrame(
                maxWidth: 1240,
                sliver: SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(0, 22, 0, 20),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(18),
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
                                    Color(0xFF2D535E),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          if (showCovers && d.coverUrl.isNotEmpty)
                            Positioned.fill(
                              child: RepaintBoundary(
                                child: Opacity(
                                  opacity: 0.24,
                                  child: ImageFiltered(
                                    imageFilter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                                    child: ModernCoverImage(
                                      coverUrl: d.coverUrl,
                                      fallbacks: d.coverFallbacks,
                                      borderRadius: 0,
                                      allowPreview: false,
                                      cacheWidthOverride: 96,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(26, 20, 28, 26),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    DesktopHoverButton(
                                      label: i18n.s.back,
                                      icon: CupertinoIcons.chevron_back,
                                      variant: DesktopButtonVariant.ghost,
                                      onDarkScene: true,
                                      height: 32,
                                      onTap: () => Navigator.of(context).pop(),
                                    ),
                                    const SizedBox(width: 8),
                                    MouseRegion(
                                      cursor: SystemMouseCursors.click,
                                      child: GestureDetector(
                                        onTap: () => _copyAlbumId(d.albumId.isNotEmpty ? d.albumId : widget.albumId),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                          decoration: BoxDecoration(
                                            color: CupertinoColors.white.withValues(alpha: 0.14),
                                            borderRadius: BorderRadius.circular(7),
                                            border: Border.all(
                                              color: CupertinoColors.white.withValues(alpha: 0.22),
                                              width: 0.7,
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                albumCode,
                                                style: const TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w700,
                                                  color: LiquidTokens.lightIce,
                                                ),
                                              ),
                                              const SizedBox(width: 5),
                                              const Icon(
                                                CupertinoIcons.doc_on_doc,
                                                size: 12,
                                                color: LiquidTokens.lightIce,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    const Spacer(),
                                    if (isLoggedIn) ...[
                                      DesktopHoverButton(
                                        label: _cloudTracked ? i18n.s.cloudTracking : i18n.s.cloudTrack,
                                        icon: _cloudTracked ? CupertinoIcons.cloud_fill : CupertinoIcons.cloud,
                                        active: _cloudTracked,
                                        variant: DesktopButtonVariant.ghost,
                                        onDarkScene: true,
                                        height: 32,
                                        loading: _cloudTrackBusy,
                                        onTap: _cloudTrackBusy ? null : _toggleCloudTrack,
                                      ),
                                      const SizedBox(width: 8),
                                    ],
                                    DesktopHoverButton(
                                      label: isTracked ? i18n.s.tracking : i18n.s.track,
                                      icon: isTracked ? CupertinoIcons.bell_fill : CupertinoIcons.bell,
                                      active: isTracked,
                                      variant: DesktopButtonVariant.ghost,
                                      onDarkScene: true,
                                      height: 32,
                                      loading: _trackBusy,
                                      onTap: _trackBusy ? null : () => _toggleTrack(d),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 20),
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Container(
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(13),
                                        border: Border.all(
                                          color: CupertinoColors.white.withValues(alpha: 0.28),
                                        ),
                                        boxShadow: [
                                          BoxShadow(
                                            color: CupertinoColors.black.withValues(alpha: 0.36),
                                            blurRadius: 24,
                                            offset: const Offset(0, 12),
                                          ),
                                        ],
                                      ),
                                      child: ModernCoverImage(
                                        coverUrl: d.coverUrl,
                                        fallbacks: d.coverFallbacks,
                                        width: 196,
                                        height: 272,
                                        borderRadius: 12,
                                        tapToPreview: true,
                                      ),
                                    ),
                                    const SizedBox(width: 26),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            i18n.td(d.title),
                                            style: const TextStyle(
                                              fontSize: 23,
                                              fontWeight: FontWeight.w700,
                                              height: 1.28,
                                              color: CupertinoColors.white,
                                            ),
                                          ),
                                          const SizedBox(height: 10),
                                          Text(
                                            [
                                              i18n.fmt(i18n.s.viewsCountTpl, {'count': d.views}),
                                              i18n.fmt(i18n.s.likesCountTpl, {'count': d.likes}),
                                              if (d.pageCount > 0) i18n.fmt(i18n.s.pagesUnitTpl, {'count': d.pageCount}),
                                              if (d.pubDate.isNotEmpty && d.pubDate != '0')
                                                i18n.fmt(i18n.s.pubDateTpl, {'date': d.pubDate}),
                                            ].join('  ·  '),
                                            style: TextStyle(
                                              fontSize: 13,
                                              color: CupertinoColors.white.withValues(alpha: 0.80),
                                            ),
                                          ),
                                          if (d.authors.isNotEmpty || d.works.isNotEmpty || d.actors.isNotEmpty) ...[
                                            const SizedBox(height: 14),
                                            Wrap(
                                              spacing: 7,
                                              runSpacing: 7,
                                              children: [
                                                for (final a in d.authors)
                                                  MouseRegion(
                                                    cursor: SystemMouseCursors.click,
                                                    child: GestureDetector(
                                                      onTap: () => openSearchQuery(a),
                                                      child: Container(
                                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
                                                        decoration: BoxDecoration(
                                                          color: LiquidTokens.lightIce.withValues(alpha: 0.22),
                                                          borderRadius: BorderRadius.circular(7),
                                                        ),
                                                        child: Text(
                                                          i18n.fmt(i18n.s.authorBadgeTpl, {'name': i18n.td(a)}),
                                                          style: const TextStyle(
                                                            fontSize: 12,
                                                            fontWeight: FontWeight.w600,
                                                            color: LiquidTokens.lightSaltMist,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                for (final w in d.works)
                                                  MouseRegion(
                                                    cursor: SystemMouseCursors.click,
                                                    child: GestureDetector(
                                                      onTap: () => openSearchQuery(w),
                                                      child: Container(
                                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
                                                        decoration: BoxDecoration(
                                                          color: const Color(0x3393C5FD),
                                                          borderRadius: BorderRadius.circular(7),
                                                        ),
                                                        child: Text(
                                                          i18n.fmt(i18n.s.workBadgeTpl, {'name': i18n.td(w)}),
                                                          style: const TextStyle(
                                                            fontSize: 12,
                                                            fontWeight: FontWeight.w600,
                                                            color: CupertinoColors.white,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                for (final act in d.actors)
                                                  MouseRegion(
                                                    cursor: SystemMouseCursors.click,
                                                    child: GestureDetector(
                                                      onTap: () => openSearchQuery(act),
                                                      child: Container(
                                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
                                                        decoration: BoxDecoration(
                                                          color: const Color(0x33F4A2A6),
                                                          borderRadius: BorderRadius.circular(7),
                                                        ),
                                                        child: Text(
                                                          i18n.fmt(i18n.s.actorBadgeTpl, {'name': i18n.td(act)}),
                                                          style: const TextStyle(
                                                            fontSize: 12,
                                                            fontWeight: FontWeight.w600,
                                                            color: CupertinoColors.white,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ],
                                          const SizedBox(height: 24),
                                          if (!isBlockedCollapsed)
                                            Wrap(
                                              spacing: 10,
                                              runSpacing: 10,
                                              children: [
                                                DesktopHoverButton(
                                                  label: historyMatch != null
                                                      ? i18n.fmt(i18n.s.continueReadingPageTpl, {'page': historyMatch.pageIndex + 1})
                                                      : (d.episodes.length == 1 && d.pageCount > 0
                                                          ? i18n.fmt(i18n.s.startReadingPagesTpl, {'pages': d.pageCount})
                                                          : i18n.s.startReading),
                                                  icon: CupertinoIcons.book_fill,
                                                  variant: DesktopButtonVariant.secondary,
                                                  onDarkScene: true,
                                                  height: 40,
                                                  padding: const EdgeInsets.symmetric(horizontal: 20),
                                                  fontSize: 13.5,
                                                  onTap: d.episodes.isEmpty
                                                      ? null
                                                      : () async {
                                                          await openReaderScreen(
                                                            context,
                                                            albumId: d.albumId,
                                                            photoId: historyMatch?.photoId ?? d.episodes.first.photoId,
                                                            title: d.title,
                                                            coverUrl: d.coverUrl,
                                                            initialPage: historyMatch?.pageIndex ?? 0,
                                                            episodes: d.episodes,
                                                          );
                                                          if (mounted) _loadLocalShelfStatus();
                                                        },
                                                ),
                                                if (isLoggedIn)
                                                  DesktopHoverButton(
                                                    label: _isFavorite ? i18n.s.favorited : i18n.s.favorite,
                                                    icon: _isFavorite ? CupertinoIcons.heart_fill : CupertinoIcons.heart,
                                                    active: _isFavorite,
                                                    variant: DesktopButtonVariant.secondary,
                                                    onDarkScene: true,
                                                    height: 40,
                                                    loading: _favBusy,
                                                    onTap: _favBusy ? null : _toggleFavorite,
                                                  ),
                                                GestureDetector(
                                                  onLongPress: () => _openLocalShelfPicker(d),
                                                  child: DesktopHoverButton(
                                                    label: _localShelfIds.length > 1
                                                        ? i18n.fmt(i18n.s.localFavSavedCountTpl, {'count': _localShelfIds.length})
                                                        : i18n.s.localFavBtn,
                                                    icon: _localShelfIds.isNotEmpty ? CupertinoIcons.star_fill : CupertinoIcons.star,
                                                    active: _localShelfIds.isNotEmpty,
                                                    variant: DesktopButtonVariant.secondary,
                                                    onDarkScene: true,
                                                    height: 40,
                                                    loading: _localFavBusy,
                                                    onTap: _localFavBusy ? null : () => _handleLocalFavTap(d),
                                                  ),
                                                ),
                                                DesktopHoverButton(
                                                  label: downloadButtonLabel,
                                                  icon: cachedPhotoIds.isNotEmpty
                                                      ? CupertinoIcons.checkmark_circle_fill
                                                      : CupertinoIcons.arrow_down_to_line,
                                                  variant: DesktopButtonVariant.secondary,
                                                  onDarkScene: true,
                                                  height: 40,
                                                  loading: activeAlbumTasks.isNotEmpty,
                                                  onTap: () => _openDownloadSheet(d),
                                                ),
                                              ],
                                            ),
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
                    ),
                  ),
                ),
              ),
              if (isBlockedCollapsed)
                DesktopSliverContentFrame(
                  maxWidth: 960,
                  sliver: SliverToBoxAdapter(
                    child: LiquidSolidCard(
                      padding: const EdgeInsets.all(22),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(CupertinoIcons.nosign, size: 19, color: CupertinoColors.destructiveRed),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  i18n.fmt(i18n.s.albumBlockedBannerTitleTpl, {'rule': blockedMatch!.raw}),
                                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            i18n.s.albumBlockedBannerDesc,
                            style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
                          ),
                          const SizedBox(height: 14),
                          Row(
                            children: [
                              DesktopHoverButton(
                                label: i18n.s.back,
                                variant: DesktopButtonVariant.secondary,
                                onTap: () => Navigator.of(context).pop(),
                              ),
                              const SizedBox(width: 10),
                              DesktopHoverButton(
                                label: i18n.s.albumBlockedReveal,
                                variant: DesktopButtonVariant.primary,
                                onTap: () => setState(() => _revealBlocked = true),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              else
                DesktopSliverContentFrame(
                  maxWidth: 1240,
                  sliver: SliverToBoxAdapter(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 64,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (d.tags.isNotEmpty || d.authors.isNotEmpty) ...[
                                LiquidSolidCard(
                                  padding: const EdgeInsets.all(16),
                                  child: Wrap(
                                    spacing: 7,
                                    runSpacing: 7,
                                    children: [
                                      for (final t in d.tags)
                                        MouseRegion(
                                          cursor: SystemMouseCursors.click,
                                          child: GestureDetector(
                                            onTap: () => openSearchQuery(t),
                                            onLongPress: () => handleCollectTagAction(context, ref, t, onSearchTag: openSearchQuery),
                                            child: Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                                              decoration: BoxDecoration(
                                                color: (localTags.any((l) => isTagMatched(l, t, i18n)) ||
                                                        (account.isLoggedIn && cloudTags.any((c) => isTagMatched(c.tag, t, i18n))))
                                                    ? LiquidTokens.accentSoft(context)
                                                    : LiquidTokens.elevated(context),
                                                borderRadius: BorderRadius.circular(7),
                                                border: Border.all(color: LiquidTokens.separator(context), width: 0.7),
                                              ),
                                              child: Text(
                                                '#${i18n.td(t)}',
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w500,
                                                  color: (localTags.any((l) => isTagMatched(l, t, i18n)) ||
                                                          (account.isLoggedIn && cloudTags.any((c) => isTagMatched(c.tag, t, i18n))))
                                                      ? LiquidTokens.accentStrong(context)
                                                      : LiquidTokens.ink(context),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      if (d.tags.isNotEmpty)
                                        DesktopHoverButton(
                                          label: i18n.s.tagsCollectTag,
                                          icon: CupertinoIcons.bookmark_fill,
                                          variant: DesktopButtonVariant.secondary,
                                          height: 28,
                                          fontSize: 11.5,
                                          padding: const EdgeInsets.symmetric(horizontal: 10),
                                          onTap: () => handleCollectTagAction(context, ref, d.tags.first, onSearchTag: openSearchQuery),
                                        ),
                                      DesktopHoverButton(
                                        label: i18n.s.albumQuickBlock,
                                        icon: CupertinoIcons.nosign,
                                        variant: DesktopButtonVariant.danger,
                                        height: 28,
                                        fontSize: 11.5,
                                        padding: const EdgeInsets.symmetric(horizontal: 10),
                                        onTap: () => _openQuickBlockSheet(d),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 16),
                              ],
                              if (d.description.trim().isNotEmpty) ...[
                                LiquidSolidCard(
                                  padding: const EdgeInsets.all(16),
                                  child: Text(
                                    i18n.td(d.description.trim()),
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      height: 1.6,
                                      color: LiquidTokens.ink(context),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 16),
                              ],
                              LiquidSolidCard(
                                padding: const EdgeInsets.all(16),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    Row(
                                      children: [
                                        Text(
                                          i18n.fmt(i18n.s.tabChaptersTpl, {'count': d.episodes.length}),
                                          style: TextStyle(
                                            fontSize: 15.5,
                                            fontWeight: FontWeight.w700,
                                            color: LiquidTokens.ink(context),
                                          ),
                                        ),
                                        const Spacer(),
                                        DesktopHoverButton(
                                          label: _epReverse ? i18n.s.reverseOrder : i18n.s.forwardOrder,
                                          icon: CupertinoIcons.arrow_up_arrow_down,
                                          variant: DesktopButtonVariant.ghost,
                                          height: 28,
                                          fontSize: 12,
                                          onTap: () => setState(() => _epReverse = !_epReverse),
                                        ),
                                        const SizedBox(width: 6),
                                        DesktopHoverButton(
                                          label: i18n.s.downloadBtn,
                                          icon: CupertinoIcons.arrow_down_to_line,
                                          variant: DesktopButtonVariant.secondary,
                                          height: 28,
                                          fontSize: 12,
                                          onTap: () => _openDownloadSheet(d),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 12),
                                    if (episodes.isEmpty)
                                      Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 20),
                                        child: Center(
                                          child: Text(
                                            i18n.s.noChapters,
                                            style: TextStyle(color: LiquidTokens.muted(context), fontSize: 13),
                                          ),
                                        ),
                                      )
                                    else
                                      LayoutBuilder(
                                        builder: (ctx, constraints) {
                                          final cols = constraints.maxWidth >= 640 ? 4 : (constraints.maxWidth >= 420 ? 3 : 2);
                                          return GridView.builder(
                                            shrinkWrap: true,
                                            physics: const NeverScrollableScrollPhysics(),
                                            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                              crossAxisCount: cols,
                                              mainAxisSpacing: 8,
                                              crossAxisSpacing: 8,
                                              mainAxisExtent: 44,
                                            ),
                                            itemCount: episodes.length,
                                            itemBuilder: (_, idx) {
                                              final ep = episodes[idx];
                                              final isLastRead = historyMatch?.photoId == ep.photoId;
                                              final isCached = cachedPhotoIds.contains(ep.photoId);
                                              final task = taskByPhotoId[ep.photoId];
                                              final label = ep.name.trim().isNotEmpty
                                                  ? i18n.td(ep.name.trim())
                                                  : i18n.fmt(i18n.s.chapterLabelTpl, {'index': ep.index, 'name': ''}).trim();
                                              return MouseRegion(
                                                cursor: SystemMouseCursors.click,
                                                child: GestureDetector(
                                                  onTap: () async {
                                                    await openReaderScreen(
                                                      context,
                                                      albumId: d.albumId,
                                                      photoId: ep.photoId,
                                                      title: d.title,
                                                      coverUrl: d.coverUrl,
                                                      initialPage: isLastRead ? (historyMatch?.pageIndex ?? 0) : 0,
                                                      episodes: d.episodes,
                                                    );
                                                    if (mounted) _loadLocalShelfStatus();
                                                  },
                                                  child: Container(
                                                    padding: const EdgeInsets.symmetric(horizontal: 10),
                                                    decoration: BoxDecoration(
                                                      color: isLastRead
                                                          ? LiquidTokens.accentSoft(ctx)
                                                          : LiquidTokens.elevated(ctx).withValues(alpha: 0.72),
                                                      borderRadius: BorderRadius.circular(9),
                                                      border: Border.all(
                                                        color: isLastRead
                                                            ? LiquidTokens.accent(ctx).withValues(alpha: 0.55)
                                                            : LiquidTokens.separator(ctx),
                                                        width: 0.8,
                                                      ),
                                                    ),
                                                    child: Row(
                                                      children: [
                                                        Expanded(
                                                          child: Text(
                                                            label,
                                                            maxLines: 1,
                                                            overflow: TextOverflow.ellipsis,
                                                            style: TextStyle(
                                                              fontSize: 12.5,
                                                              fontWeight: isLastRead ? FontWeight.w700 : FontWeight.w500,
                                                              color: isLastRead
                                                                  ? LiquidTokens.accentStrong(ctx)
                                                                  : LiquidTokens.ink(ctx),
                                                            ),
                                                          ),
                                                        ),
                                                        if (task != null && task.status.isActive)
                                                          const CupertinoActivityIndicator(radius: 6)
                                                        else if (isCached)
                                                          Icon(
                                                            CupertinoIcons.checkmark_circle_fill,
                                                            size: 13,
                                                            color: LiquidTokens.isDark(ctx)
                                                                ? LiquidTokens.successDark
                                                                : LiquidTokens.successLight,
                                                          ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              );
                                            },
                                          );
                                        },
                                      ),
                                  ],
                                ),
                              ),
                              if (visibleRelated.isNotEmpty) ...[
                                const SizedBox(height: 22),
                                DesktopHorizontalShelf(
                                  title: i18n.s.relatedComics,
                                  itemCount: visibleRelated.length,
                                  height: 266,
                                  itemSpacing: 12,
                                  itemBuilder: (ctx, i) {
                                    final rel = visibleRelated[i];
                                    return SizedBox(
                                      width: 158,
                                      child: ModernComicCard(
                                        album: rel,
                                        onTap: () => openAlbumDetailScreen(
                                          context,
                                          rel.albumId,
                                          initialSummary: rel,
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 22),
                        Expanded(
                          flex: 36,
                          child: LiquidSolidCard(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        i18n.fmt(i18n.s.tabCommentsTpl, {'count': d.commentCount}),
                                        style: TextStyle(
                                          fontSize: 15.5,
                                          fontWeight: FontWeight.w700,
                                          color: LiquidTokens.ink(context),
                                        ),
                                      ),
                                    ),
                                    DesktopHoverButton(
                                      label: i18n.s.postCommentTitle,
                                      icon: CupertinoIcons.chat_bubble_text,
                                      variant: DesktopButtonVariant.secondary,
                                      height: 28,
                                      fontSize: 12,
                                      onTap: () => _openPostComment(),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                if (_commentsLoading)
                                  const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 28),
                                    child: Center(child: CupertinoActivityIndicator()),
                                  )
                                else if (_comments.isEmpty)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 28),
                                    child: Center(
                                      child: Text(
                                        i18n.s.noComments,
                                        style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
                                      ),
                                    ),
                                  )
                                else ...[
                                  for (final c in _comments)
                                    CommentCardTile(
                                      comment: c,
                                      onReply: () => _openPostComment(replyTo: c),
                                    ),
                                  const SizedBox(height: 6),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      DesktopHoverButton(
                                        label: i18n.s.prevPage,
                                        variant: DesktopButtonVariant.ghost,
                                        height: 30,
                                        onTap: _commentPage > 1
                                            ? () => _loadCommentsPage(_commentPage - 1)
                                            : null,
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 10),
                                        child: Text(
                                          '$_commentPage',
                                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                        ),
                                      ),
                                      DesktopHoverButton(
                                        label: i18n.s.nextPage,
                                        variant: DesktopButtonVariant.ghost,
                                        height: 30,
                                        onTap: _comments.length >= 10
                                            ? () => _loadCommentsPage(_commentPage + 1)
                                            : null,
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 40)),
            ],
          ),
          if (_actionBanner != null)
            Positioned(
              left: 24,
              right: 24,
              bottom: 24,
              child: IgnorePointer(
                child: Center(
                  child: LiquidGlassSurface(
                    variant: LiquidGlassVariant.tinted,
                    onDarkScene: true,
                    borderRadius: 10,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                    child: Text(
                      _actionBanner!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: CupertinoColors.white,
                        fontSize: 13,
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
