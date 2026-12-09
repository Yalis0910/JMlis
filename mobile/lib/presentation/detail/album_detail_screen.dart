import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../explore/explore_screen.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/liquid_glass.dart';

enum _DetailTab { intro, chapters, comments }

class AlbumDetailScreen extends ConsumerStatefulWidget {
  final String albumId;
  final ComicDetail? initialDetail;
  const AlbumDetailScreen({super.key, required this.albumId, this.initialDetail});

  @override
  ConsumerState<AlbumDetailScreen> createState() => _AlbumDetailScreenState();
}

class _AlbumDetailScreenState extends ConsumerState<AlbumDetailScreen> {
  ComicDetail? _detail;
  List<CommentItemModel> _comments = const [];
  bool _loading = true;
  bool _commentsLoading = false;
  bool _favBusy = false;
  bool _trackBusy = false;
  bool _isFavorite = false;
  bool _epReverse = false;
  bool _showAllChapters = false;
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
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadCommentsPage(1));
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _commentsLoading = true;
      _error = null;
    });
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final detailFuture = src.getAlbumDetail(widget.albumId);
      final commentsFuture = src
          .getComments(widget.albumId, page: _commentPage)
          .catchError((_) => const <CommentItemModel>[]);

      final d = await detailFuture;
      if (mounted) {
        setState(() {
          _detail = d;
          _isFavorite = d.isFavorite;
          _loading = false;
        });
      }

      final c = await commentsFuture;
      if (mounted) {
        setState(() {
          _comments = c;
          _commentsLoading = false;
        });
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
    setState(() {
      _commentPage = page;
      _commentsLoading = true;
    });
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final c = await src.getComments(widget.albumId, page: page);
      if (mounted) {
        setState(() => _comments = c);
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _commentsLoading = false);
    }
  }

  Future<String?> _pickCloudFolder(List<FavoriteFolder> folders, {String title = '选择云端收藏夹'}) {
    return showCupertinoModalPopup<String>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(title),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx, '0'),
            child: const Text('默认收藏夹 (全部)'),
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
          child: const Text('取消'),
        ),
      ),
    );
  }

  Future<void> _toggleFavorite() async {
    if (_favBusy) return;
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
              title: const Text('管理云端收藏'),
              actions: [
                CupertinoActionSheetAction(
                  onPressed: () => Navigator.pop(ctx, 'move'),
                  child: const Text('添加到其他云端文件夹'),
                ),
                CupertinoActionSheetAction(
                  isDestructiveAction: true,
                  onPressed: () => Navigator.pop(ctx, 'remove'),
                  child: const Text('取消收藏'),
                ),
              ],
              cancelButton: CupertinoActionSheetAction(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('关闭'),
              ),
            ),
          );
          if (action == null) {
            if (mounted) setState(() => _favBusy = false);
            return;
          }
          if (action == 'move') {
            if (!mounted) return;
            final chosen = await _pickCloudFolder(favPage.folders, title: '选择目标云端文件夹');
            if (chosen == null) {
              if (mounted) setState(() => _favBusy = false);
              return;
            }
            await src.addFavorite(widget.albumId, folderId: chosen);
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
            title: const Text('收藏操作失败'),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx))],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _favBusy = false);
    }
  }

  Future<String?> _pickOfflineFolderForDownload() async {
    final folders = ref.read(hybridControllerProvider).offlineFolders;
    if (folders.isEmpty) return '';
    return showCupertinoModalPopup<String>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: const Text('保存到哪个本地文件夹'),
        message: const Text('可在「书架 → 本地书单 → 已下载漫画」随时调整'),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx, ''),
            child: const Text('未分类（默认）'),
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
          child: const Text('取消'),
        ),
      ),
    );
  }

  Future<void> _enqueueOfflineDownload(ComicDetail d, List<ComicEpisode> targets) async {
    if (targets.isEmpty) return;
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
        title: Text(added > 0 ? '已加入下载队列' : '已在下载队列中'),
        content: Text(
          added > 0
              ? '已将 $added 话加入手机离线下载队列，离开此页面仍会在后台持续下载。可在「书架 → 本地书单 → 已下载漫画」查看实时进度。'
              : '所选章节正在队列或下载中，无需重复添加。',
        ),
        actions: [
          CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx)),
        ],
      ),
    );
  }

  Future<void> _triggerServerDownload(String downloadType) async {
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final taskId = await src.createServerDownload(widget.albumId, downloadType: downloadType);
      if (mounted) {
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: const Text('已创建下载任务'),
            content: Text(taskId.isNotEmpty ? '服务端下载任务 #$taskId 已加入队列' : '服务端已开始下载'),
            actions: [
              CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx)),
            ],
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: const Text('创建下载失败'),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [
              CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx)),
            ],
          ),
        );
      }
    }
  }

  Future<void> _openLocalShelfPicker(ComicDetail d) async {
    final ctrl = ref.read(hybridControllerProvider.notifier);
    try {
      final results = await Future.wait([
        ctrl.listShelves(),
        ctrl.listAlbumShelves(d.albumId),
      ]);
      var shelves = results[0] as List<LocalShelfModel>;
      var joined = (results[1] as List<String>).toSet();
      if (!mounted) return;

      await showCupertinoModalPopup<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setSheetState) {
            Future<void> createAndAdd() async {
              final textCtrl = TextEditingController();
              final name = await showCupertinoDialog<String>(
                context: ctx,
                builder: (dctx) => CupertinoAlertDialog(
                  title: const Text('新建本地书单'),
                  content: Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: CupertinoTextField(controller: textCtrl, placeholder: '输入书单名称'),
                  ),
                  actions: [
                    CupertinoDialogAction(child: const Text('取消'), onPressed: () => Navigator.pop(dctx)),
                    CupertinoDialogAction(
                      isDefaultAction: true,
                      onPressed: () => Navigator.pop(dctx, textCtrl.text.trim()),
                      child: const Text('创建并加入'),
                    ),
                  ],
                ),
              );
              textCtrl.dispose();
              if (name == null || name.isEmpty) return;
              final created = await ctrl.saveShelf(name);
              await ctrl.addShelfItem(
                created.shelfId,
                albumId: d.albumId,
                title: d.title,
                author: d.authors.join(', '),
                coverUrl: d.coverUrl,
                tags: d.tags,
              );
              shelves = await ctrl.listShelves();
              joined.add(created.shelfId);
              if (ctx.mounted) setSheetState(() {});
            }

            Future<void> manageShelf(LocalShelfModel s) async {
              final action = await showCupertinoModalPopup<String>(
                context: ctx,
                builder: (actx) => CupertinoActionSheet(
                  title: Text(s.name),
                  actions: [
                    CupertinoActionSheetAction(
                      onPressed: () => Navigator.pop(actx, 'rename'),
                      child: const Text('重命名文件夹'),
                    ),
                    CupertinoActionSheetAction(
                      isDestructiveAction: true,
                      onPressed: () => Navigator.pop(actx, 'delete'),
                      child: const Text('删除文件夹'),
                    ),
                  ],
                  cancelButton: CupertinoActionSheetAction(
                    onPressed: () => Navigator.pop(actx),
                    child: const Text('取消'),
                  ),
                ),
              );
              if (action == 'rename' && ctx.mounted) {
                final textCtrl = TextEditingController(text: s.name);
                final nextName = await showCupertinoDialog<String>(
                  context: ctx,
                  builder: (dctx) => CupertinoAlertDialog(
                    title: const Text('重命名本地书单'),
                    content: Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: CupertinoTextField(controller: textCtrl, placeholder: '输入新名称'),
                    ),
                    actions: [
                      CupertinoDialogAction(child: const Text('取消'), onPressed: () => Navigator.pop(dctx)),
                      CupertinoDialogAction(
                        isDefaultAction: true,
                        onPressed: () => Navigator.pop(dctx, textCtrl.text.trim()),
                        child: const Text('保存'),
                      ),
                    ],
                  ),
                );
                textCtrl.dispose();
                if (nextName != null && nextName.isNotEmpty && nextName != s.name) {
                  await ctrl.saveShelf(nextName, shelfId: s.shelfId);
                  shelves = await ctrl.listShelves();
                  if (ctx.mounted) setSheetState(() {});
                }
              } else if (action == 'delete' && ctx.mounted) {
                await ctrl.deleteShelf(s.shelfId);
                joined.remove(s.shelfId);
                shelves = await ctrl.listShelves();
                if (ctx.mounted) setSheetState(() {});
              }
            }

            return ClipRRect(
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
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('加入本地书单', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                            CupertinoButton(
                              padding: EdgeInsets.zero,
                              onPressed: createAndAdd,
                              child: const Text('+ 新建'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Expanded(
                          child: shelves.isEmpty
                              ? Center(
                                  child: Text(
                                    '暂无本地书单，点击右上角「+ 新建」',
                                    style: TextStyle(color: LiquidTokens.muted(ctx)),
                                  ),
                                )
                              : LiquidSolidCard(
                                  padding: EdgeInsets.zero,
                                  child: ListView.separated(
                                    itemCount: shelves.length,
                                    separatorBuilder: (_, __) => Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                                    itemBuilder: (_, idx) {
                                      final s = shelves[idx];
                                      final active = joined.contains(s.shelfId);
                                      return CupertinoListTile(
                                        title: Text(s.name),
                                        subtitle: Text('${s.itemCount} 部作品'),
                                        trailing: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              active ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.circle,
                                              color: active ? LiquidTokens.accentStrong(ctx) : LiquidTokens.muted(ctx),
                                            ),
                                            const SizedBox(width: 6),
                                            CupertinoButton(
                                              padding: const EdgeInsets.all(4),
                                              onPressed: () => manageShelf(s),
                                              child: Icon(
                                                CupertinoIcons.ellipsis,
                                                size: 18,
                                                color: LiquidTokens.muted(ctx),
                                              ),
                                            ),
                                          ],
                                        ),
                                        onTap: () async {
                                          if (active) {
                                            await ctrl.removeShelfItem(s.shelfId, d.albumId);
                                            joined.remove(s.shelfId);
                                          } else {
                                            await ctrl.addShelfItem(
                                              s.shelfId,
                                              albumId: d.albumId,
                                              title: d.title,
                                              author: d.authors.join(', '),
                                              coverUrl: d.coverUrl,
                                              tags: d.tags,
                                            );
                                            joined.add(s.shelfId);
                                          }
                                          shelves = await ctrl.listShelves();
                                          if (ctx.mounted) setSheetState(() {});
                                        },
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
            );
          },
        ),
      );
    } catch (e) {
      if (mounted) {
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: const Text('读取书单失败'),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx))],
          ),
        );
      }
    }
  }

  Future<void> _openChapterCachePicker(ComicDetail d) async {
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
                  const Text('选择要离线缓存的章节', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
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
                              '第 ${ep.index} 话 ${ep.name}'.trim(),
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
        ? '当前有 ${activeTasks.length} 个章节正在后台下载（可在「书架 → 本地书单 → 已下载漫画」查看明细）'
        : pausedOrFailed.isNotEmpty
            ? '当前有 ${pausedOrFailed.length} 个章节已暂停或待重试'
            : (supportsServer
                ? '可下载到手机离线阅读，或创建局域网电脑端下载任务'
                : '将解密后的漫画章节下载到手机本地，支持后台队列与断网阅读');

    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: const Text('下载漫画'),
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
              child: const Text('暂停当前手机下载'),
            ),
          if (pausedOrFailed.isNotEmpty)
            CupertinoActionSheetAction(
              onPressed: () async {
                Navigator.pop(ctx);
                for (final t in pausedOrFailed) {
                  await ctrl.resumeOfflineTask(t.taskId);
                }
              },
              child: Text('继续 / 重试手机下载 (${pausedOrFailed.length} 话)'),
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
              child: const Text('取消本作未完成的下载任务'),
            ),
          if (hasEpisodes && d.episodes.length == 1)
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _enqueueOfflineDownload(d, [d.episodes.first]);
              },
              child: const Text('下载到手机（离线阅读）'),
            ),
          if (hasEpisodes && d.episodes.length > 1) ...[
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _enqueueOfflineDownload(d, [d.episodes.first]);
              },
              child: Text('下载第 ${d.episodes.first.index} 话到手机'),
            ),
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _openChapterCachePicker(d);
              },
              child: const Text('选择章节下载到手机'),
            ),
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _enqueueOfflineDownload(d, d.episodes);
              },
              child: Text('下载全部到手机 (${d.episodes.length} 话)'),
            ),
          ],
          if (supportsServer) ...[
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _triggerServerDownload('folder');
              },
              child: const Text('下载到电脑服务端 · 图片文件夹'),
            ),
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _triggerServerDownload('zip');
              },
              child: const Text('下载到电脑服务端 · ZIP 压缩包'),
            ),
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _triggerServerDownload('pdf');
              },
              child: const Text('下载到电脑服务端 · PDF 文档'),
            ),
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                _triggerServerDownload('long_img');
              },
              child: const Text('下载到电脑服务端 · 长图 PNG'),
            ),
          ],
        ],
        cancelButton: CupertinoActionSheetAction(
          isDestructiveAction: true,
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
      ),
    );
  }

  Future<void> _openPostComment({CommentItemModel? replyTo}) async {
    final src = ref.read(hybridControllerProvider.notifier).activeSource;
    if (!src.supportsPostingComments) {
      showCupertinoDialog(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: const Text('暂不支持直连发表评论'),
          content: const Text('当前处于直连模式，仅支持浏览评论。如需发表评论或回复请切换至局域网服务端模式。'),
          actions: [CupertinoDialogAction(child: const Text('知道了'), onPressed: () => Navigator.pop(ctx))],
        ),
      );
      return;
    }

    final ctrl = TextEditingController();
    var spoiler = false;
    final sent = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => CupertinoAlertDialog(
          title: Text(replyTo != null ? '回复 @${replyTo.username.isEmpty ? "匿名读者" : replyTo.username}' : '发表评论'),
          content: Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CupertinoTextField(
                  controller: ctrl,
                  placeholder: '写下你的评论（需服务端已登录 JM 账号）',
                  maxLines: 3,
                ),
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('包含剧透', style: TextStyle(fontSize: 13)),
                    CupertinoSwitch(
                      value: spoiler,
                      onChanged: (v) => setDialogState(() => spoiler = v),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            CupertinoDialogAction(child: const Text('取消'), onPressed: () => Navigator.pop(ctx, false)),
            CupertinoDialogAction(
              isDefaultAction: true,
              child: const Text('发送'),
              onPressed: () async {
                final txt = ctrl.text.trim();
                if (txt.isEmpty) return;
                await src.postComment(
                  widget.albumId,
                  txt,
                  commentId: replyTo?.cid,
                  spoiler: spoiler,
                );
                if (ctx.mounted) Navigator.pop(ctx, true);
              },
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
    setState(() => _trackBusy = true);
    try {
      await ref.read(hybridControllerProvider.notifier).toggleTracked(d);
    } catch (e) {
      if (mounted) {
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: const Text('追漫操作失败'),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx))],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _trackBusy = false);
    }
  }

  Widget _buildHeroBanner(BuildContext context, ComicDetail d, bool showCovers, bool isTracked) {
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
          if (showCovers)
            Positioned.fill(
              child: Opacity(
                opacity: 0.28,
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 26, sigmaY: 26),
                  child: ModernCoverImage(
                    coverUrl: d.coverUrl,
                    fallbacks: d.coverFallbacks,
                    borderRadius: 0,
                    allowPreview: false,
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
                      child: const LiquidGlassSurface(
                        variant: LiquidGlassVariant.clear,
                        onDarkScene: true,
                        borderRadius: 999,
                        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(CupertinoIcons.back, size: 16, color: CupertinoColors.white),
                            SizedBox(width: 4),
                            Text(
                              '返回',
                              style: TextStyle(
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
                              isTracked ? '追漫中' : '追漫',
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
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                            decoration: BoxDecoration(
                              color: CupertinoColors.white.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              'JM${d.albumId}',
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: LiquidTokens.lightIce,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            d.title,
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
                              '${d.views} 阅读',
                              '${d.likes} 喜欢',
                              if (d.pageCount > 0) '${d.pageCount} 页',
                              if (d.pubDate.isNotEmpty && d.pubDate != '0') '发布 ${d.pubDate}',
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
                                          initialSearchType: 'author',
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
                                        '作者: $a',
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
                                          initialSearchType: 'work',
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
                                        '原作: $w',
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
                                          initialSearchType: 'actor',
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
                                        '角色: $act',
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
                  children: d.tags
                      .map(
                        (t) => GestureDetector(
                          onTap: () => Navigator.of(context).push(
                            CupertinoPageRoute(
                              builder: (_) => ExploreScreen(
                                initialQuery: t,
                                initialSearchType: 'tag',
                              ),
                            ),
                          ),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: LiquidTokens.solid(context),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: LiquidTokens.separator(context)),
                            ),
                            child: Text('#$t', style: const TextStyle(fontSize: 12)),
                          ),
                        ),
                      )
                      .toList(),
                ),
                const SizedBox(height: 14),
              ],
              LiquidSolidCard(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('作品简介', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 8),
                    Text(
                      d.description.isNotEmpty ? d.description : '暂无简介',
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.55,
                        color: LiquidTokens.muted(context),
                      ),
                    ),
                    Builder(
                      builder: (ctx) {
                        final introMeta = <String>[
                          if (d.episodes.length == 1 && d.pageCount > 0) '单章节 (${d.pageCount}P)',
                          if (d.episodes.length > 1 && d.pageCount > 0) '共 ${d.episodes.length} 话 · ${d.pageCount}P',
                          if (d.pubDate.isNotEmpty && d.pubDate != '0') '发布时间：${d.pubDate}',
                          if (d.updateDate.isNotEmpty && d.updateDate != '0') '更新时间：${d.updateDate}',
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
                  const Text('相关推荐', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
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
                            onTap: () => openAlbumDetailScreen(context, rel.albumId),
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
                      ? '共 1 话 (${d.pageCount}P)'
                      : '共 ${d.episodes.length} 话',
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
                              '查看全部',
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
                          _epReverse ? '倒序' : '正序',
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
                child: Text('暂无章节', style: TextStyle(color: LiquidTokens.muted(context))),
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
                  OfflineTaskStatus.running =>
                    epTask.totalPages > 0 ? '${epTask.completedPages}/${epTask.totalPages}页' : '下载中',
                  OfflineTaskStatus.queued => '排队中',
                  OfflineTaskStatus.paused => '已暂停',
                  OfflineTaskStatus.failed => '失败',
                  _ => null,
                };
              } else if (isCached) {
                statusBadge = '已离线';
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
                    '第 ${ep.index} 话 ${ep.name}'.trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w500,
                      color: isCurrent ? LiquidTokens.accentStrong(ctx) : LiquidTokens.ink(ctx),
                    ),
                  ),
                  subtitle: d.episodes.length == 1 && d.pageCount > 0
                      ? Text(
                          '单章节 · 共 ${d.pageCount}P',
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
                            '上次阅读',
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
                  _showAllChapters ? '收起部分章节' : '查看全部 (${d.episodes.length} 话)',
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
                  '全部评论 (${d.commentCount})',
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
                      '写评论',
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
                child: Text('暂无评论', style: TextStyle(color: LiquidTokens.muted(context))),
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

  @override
  Widget build(BuildContext context) {
    final d = _detail;
    final history = ref.watch(hybridControllerProvider.select((s) => s.history));
    final showCovers = ref.watch(hybridControllerProvider.select((s) => s.settings.showCovers));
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

    String downloadButtonLabel = '下载';
    if (activeAlbumTasks.isNotEmpty) {
      if (activeAlbumTasks.length > 1) {
        final completedInBatch = albumTasks
            .where((t) => t.status == OfflineTaskStatus.completed)
            .length;
        final totalInBatch = completedInBatch + activeAlbumTasks.length;
        downloadButtonLabel = runningTask != null && runningTask.totalPages > 0
            ? '${runningTask.completedPages}/${runningTask.totalPages}'
            : '$completedInBatch/$totalInBatch话';
      } else if (runningTask != null && runningTask.totalPages > 0) {
        downloadButtonLabel = '${runningTask.completedPages}/${runningTask.totalPages}页';
      } else {
        downloadButtonLabel = '队列中';
      }
    } else if (hasPausedOrFailed) {
      downloadButtonLabel = '已暂停';
    } else if (cachedPhotoIds.isNotEmpty) {
      downloadButtonLabel = '已离线';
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

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: _loading
          ? const Center(child: CupertinoActivityIndicator(radius: 14))
          : d == null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('加载失败${_error != null ? ": $_error" : ""}'),
                      const SizedBox(height: 12),
                      CupertinoButton.filled(onPressed: _load, child: const Text('重试')),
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
                                LiquidSegmentedPill<_DetailTab>(
                                  value: _activeTab,
                                  items: [
                                    (value: _DetailTab.intro, label: '介绍'),
                                    (value: _DetailTab.chapters, label: '目录 (${d.episodes.length})'),
                                    (value: _DetailTab.comments, label: '评论 (${d.commentCount})'),
                                  ],
                                  onChanged: (t) => setState(() => _activeTab = t),
                                ),
                              ],
                            ),
                          ),
                        ),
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
                        SliverToBoxAdapter(child: SizedBox(height: bottomInset + 108)),
                      ],
                    ),
                    // Floating Liquid Glass Action Dock at bottom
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
                                    : () => openReaderScreen(
                                          context,
                                          albumId: d.albumId,
                                          photoId: historyMatch?.photoId ?? d.episodes.first.photoId,
                                          title: d.title,
                                          coverUrl: d.coverUrl,
                                          initialPage: historyMatch?.pageIndex ?? 0,
                                          episodes: d.episodes,
                                        ),
                                child: Opacity(
                                  opacity: d.episodes.isEmpty ? 0.5 : 1.0,
                                  child: Container(
                                    height: 46,
                                    padding: const EdgeInsets.symmetric(horizontal: 14),
                                    decoration: BoxDecoration(
                                      color: LiquidTokens.scene(context),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    alignment: Alignment.center,
                                    child: Row(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(CupertinoIcons.book_fill, size: 16, color: CupertinoColors.white),
                                        const SizedBox(width: 6),
                                        Flexible(
                                          child: Text(
                                            historyMatch != null
                                                ? '继续阅读 (第${historyMatch.pageIndex + 1}页)'
                                                : (d.episodes.length == 1 && d.pageCount > 0
                                                    ? '开始阅读 (${d.pageCount}P)'
                                                    : '开始阅读'),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: CupertinoColors.white,
                                              fontSize: 14.5,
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
                                padding: const EdgeInsets.symmetric(horizontal: 13),
                                decoration: BoxDecoration(
                                  color: LiquidTokens.solid(context),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(color: LiquidTokens.separator(context)),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      _isFavorite ? CupertinoIcons.heart_fill : CupertinoIcons.heart,
                                      size: 18,
                                      color: _isFavorite
                                          ? CupertinoColors.systemRed
                                          : LiquidTokens.muted(context),
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      _isFavorite ? '已收藏' : '收藏',
                                      style: TextStyle(
                                        color: _isFavorite
                                            ? CupertinoColors.systemRed
                                            : LiquidTokens.ink(context),
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            LiquidSpringControl(
                              onTap: () => _openLocalShelfPicker(d),
                              child: Container(
                                height: 46,
                                padding: const EdgeInsets.symmetric(horizontal: 11),
                                decoration: BoxDecoration(
                                  color: LiquidTokens.solid(context),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(color: LiquidTokens.separator(context)),
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  CupertinoIcons.folder_badge_plus,
                                  size: 18,
                                  color: LiquidTokens.accentStrong(context),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            LiquidSpringControl(
                              onTap: () => _openDownloadSheet(d),
                              child: Container(
                                height: 46,
                                padding: const EdgeInsets.symmetric(horizontal: 13),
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
                                      const CupertinoActivityIndicator(radius: 8)
                                    else
                                      Icon(
                                        cachedPhotoIds.isNotEmpty
                                            ? CupertinoIcons.checkmark_circle_fill
                                            : CupertinoIcons.arrow_down_to_line,
                                        size: 17,
                                        color: LiquidTokens.accentStrong(context),
                                      ),
                                    const SizedBox(width: 5),
                                    Text(
                                      downloadButtonLabel,
                                      style: TextStyle(
                                        color: LiquidTokens.accentStrong(context),
                                        fontSize: 13.5,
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
                  ],
                ),
    );
  }
}
