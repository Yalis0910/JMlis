import 'dart:async';
import 'dart:io';

import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/repositories/offline_archive_helper.dart';
import '../../data/sources/comic_data_source.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/liquid_glass.dart';

class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  String _tab = 'fav';
  FavoritePageResult? _favResult;
  List<FavoriteFolder> _folders = const [];
  String _folderId = '0';
  String _orderBy = 'mr';
  int _page = 1;
  bool _favLoading = false;
  String? _favError;

  final Map<String, FavoritePageResult> _favCache = {};
  int _favRequestSeq = 0;

  String _shelfSubTab = 'items'; // 'items' | 'downloaded'
  String _offlineFolderId = 'all'; // 'all' | '' | folderId
  String _offlineOrderBy = 'recent'; // 'recent' | 'title'

  List<LocalShelfModel> _shelves = const [];
  String _selectedShelfId = '';
  List<LocalShelfItemModel> _shelfItems = const [];
  bool _shelvesLoading = false;

  List<LocalLibraryItem> _lanLibrary = const [];
  bool _lanLibLoading = false;
  final TextEditingController _lanSearchCtrl = TextEditingController();
  String _lanQuery = '';
  String _lanFormat = 'all'; // 'all' | 'folder' | 'zip'
  String _lanSort = 'default'; // 'default' | 'size' | 'pages' | 'title'
  bool _checkingTracked = false;

  List<ServerDownloadTask> _dlTasks = const [];
  bool _dlLoading = false;
  Timer? _dlPollTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadFavorites();
      _loadShelves();
      ref.read(hybridControllerProvider.notifier).refreshOfflineState();
    });
  }

  @override
  void dispose() {
    _dlPollTimer?.cancel();
    _lanSearchCtrl.dispose();
    super.dispose();
  }

  String _favCacheKey(ActiveMode mode) => '${mode.name}|$_folderId|$_orderBy|$_page';

  Future<void> _loadFavorites({bool forceRefresh = false}) async {
    final hybrid = ref.read(hybridControllerProvider);
    if (!hybrid.account.isLoggedIn) return;
    final key = _favCacheKey(hybrid.activeMode);
    if (!forceRefresh && _favCache.containsKey(key)) {
      final cached = _favCache[key]!;
      setState(() {
        _favResult = cached;
        if (cached.folders.isNotEmpty || _folderId == '0') {
          _folders = cached.folders;
        }
        _favLoading = false;
        _favError = null;
      });
      return;
    }

    final reqId = ++_favRequestSeq;
    setState(() {
      _favLoading = true;
      _favError = null;
    });
    try {
      final res = await ref
          .read(hybridControllerProvider.notifier)
          .activeSource
          .getFavorites(page: _page, folderId: _folderId, orderBy: _orderBy);
      if (mounted && reqId == _favRequestSeq) {
        _favCache[key] = res;
        setState(() {
          _favResult = res;
          if (res.folders.isNotEmpty || _folderId == '0') {
            _folders = res.folders;
          }
        });
      }
    } catch (e) {
      if (mounted && reqId == _favRequestSeq) {
        setState(() => _favError = '$e');
      }
    } finally {
      if (mounted && reqId == _favRequestSeq) {
        setState(() => _favLoading = false);
      }
    }
  }

  Future<void> _createOfflineFolder() async {
    final ctrl = TextEditingController();
    final name = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('新建离线文件夹'),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: CupertinoTextField(controller: ctrl, placeholder: '输入文件夹名称'),
        ),
        actions: [
          CupertinoDialogAction(child: const Text('取消'), onPressed: () => Navigator.pop(ctx)),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty) return;
    final created = await ref.read(hybridControllerProvider.notifier).createOfflineFolder(name);
    if (mounted) {
      setState(() => _offlineFolderId = created.folderId);
    }
  }

  Future<void> _renameOfflineFolder(OfflineFolderModel folder) async {
    final ctrl = TextEditingController(text: folder.name);
    final name = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('重命名文件夹'),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: CupertinoTextField(controller: ctrl, placeholder: '输入新名称'),
        ),
        actions: [
          CupertinoDialogAction(child: const Text('取消'), onPressed: () => Navigator.pop(ctx)),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty || name == folder.name) return;
    await ref.read(hybridControllerProvider.notifier).renameOfflineFolder(folder.folderId, name);
  }

  Future<void> _deleteOfflineFolder(OfflineFolderModel folder) async {
    final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('删除离线文件夹'),
        content: Text('确定删除「${folder.name}」吗？（文件夹内已下载的漫画会保留并移回「未分类」）'),
        actions: [
          CupertinoDialogAction(child: const Text('取消'), onPressed: () => Navigator.pop(ctx, false)),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ref.read(hybridControllerProvider.notifier).deleteOfflineFolder(folder.folderId);
    if (mounted && _offlineFolderId == folder.folderId) {
      setState(() => _offlineFolderId = 'all');
    }
  }

  Future<void> _openOfflineFolderManageSheet(OfflineFolderModel folder) async {
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(folder.name),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () {
              Navigator.pop(ctx);
              _renameOfflineFolder(folder);
            },
            child: const Text('重命名文件夹'),
          ),
          CupertinoActionSheetAction(
            isDestructiveAction: true,
            onPressed: () {
              Navigator.pop(ctx);
              _deleteOfflineFolder(folder);
            },
            child: const Text('删除文件夹'),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
      ),
    );
  }

  Future<void> _pickMoveOfflineFolder(String albumId, String currentFolderId) async {
    final folders = ref.read(hybridControllerProvider).offlineFolders;
    final chosen = await showCupertinoModalPopup<String>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: const Text('移动到文件夹'),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx, ''),
            child: Text(currentFolderId.isEmpty ? '✓ 未分类' : '未分类'),
          ),
          for (final f in folders)
            CupertinoActionSheetAction(
              onPressed: () => Navigator.pop(ctx, f.folderId),
              child: Text(currentFolderId == f.folderId ? '✓ ${f.name}' : f.name),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          isDestructiveAction: true,
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
      ),
    );
    if (chosen == null || chosen == currentFolderId) return;
    await ref.read(hybridControllerProvider.notifier).moveOfflineAlbumToFolder(albumId, chosen);
  }

  Future<void> _loadShelves() async {
    setState(() => _shelvesLoading = true);
    try {
      final ctrl = ref.read(hybridControllerProvider.notifier);
      final list = await ctrl.listShelves();
      final activeId = _selectedShelfId.isNotEmpty && list.any((s) => s.shelfId == _selectedShelfId)
          ? _selectedShelfId
          : (list.isNotEmpty ? list.first.shelfId : '');
      final items = activeId.isNotEmpty ? await ctrl.listShelfItems(activeId) : const <LocalShelfItemModel>[];
      if (mounted) {
        setState(() {
          _shelves = list;
          _selectedShelfId = activeId;
          _shelfItems = items;
        });
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _shelvesLoading = false);
    }
  }

  Future<void> _createShelf() async {
    final ctrl = TextEditingController();
    final name = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('新建本地书单'),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: CupertinoTextField(controller: ctrl, placeholder: '输入书单名称'),
        ),
        actions: [
          CupertinoDialogAction(child: const Text('取消'), onPressed: () => Navigator.pop(ctx)),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty) return;
    final created = await ref.read(hybridControllerProvider.notifier).saveShelf(name);
    if (mounted) {
      setState(() => _selectedShelfId = created.shelfId);
      _loadShelves();
    }
  }

  Future<void> _renameShelf(LocalShelfModel shelf) async {
    final ctrl = TextEditingController(text: shelf.name);
    final name = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('重命名书单'),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: CupertinoTextField(controller: ctrl, placeholder: '输入新名称'),
        ),
        actions: [
          CupertinoDialogAction(child: const Text('取消'), onPressed: () => Navigator.pop(ctx)),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty || name == shelf.name) return;
    await ref.read(hybridControllerProvider.notifier).saveShelf(name, shelfId: shelf.shelfId);
    if (mounted) _loadShelves();
  }

  Future<void> _deleteShelf(LocalShelfModel shelf) async {
    final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('删除本地书单'),
        content: Text('确定删除「${shelf.name}」吗？（不会删除已下载的本地漫画文件）'),
        actions: [
          CupertinoDialogAction(child: const Text('取消'), onPressed: () => Navigator.pop(ctx, false)),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ref.read(hybridControllerProvider.notifier).deleteShelf(shelf.shelfId);
    if (mounted) {
      if (_selectedShelfId == shelf.shelfId) _selectedShelfId = '';
      _loadShelves();
    }
  }

  Future<void> _openShelfManageSheet(LocalShelfModel shelf) async {
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(shelf.name),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () {
              Navigator.pop(ctx);
              _renameShelf(shelf);
            },
            child: const Text('重命名文件夹'),
          ),
          CupertinoActionSheetAction(
            isDestructiveAction: true,
            onPressed: () {
              Navigator.pop(ctx);
              _deleteShelf(shelf);
            },
            child: const Text('删除文件夹'),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
      ),
    );
  }

  Future<void> _loadLanLibrary({bool scan = false}) async {
    if (ref.read(hybridControllerProvider).activeMode != ActiveMode.lanServer) return;
    setState(() => _lanLibLoading = true);
    try {
      final lan = ref.read(hybridControllerProvider.notifier).lanSource;
      final items = scan ? await lan.scanLocalLibrary() : await lan.listLocalLibrary();
      if (mounted) setState(() => _lanLibrary = items);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _lanLibLoading = false);
    }
  }

  Future<void> _cacheLanItemOffline(LocalLibraryItem item) async {
    final folders = ref.read(hybridControllerProvider).offlineFolders;
    var folderId = '';
    if (folders.isNotEmpty) {
      final chosen = await showCupertinoModalPopup<String>(
        context: context,
        builder: (ctx) => CupertinoActionSheet(
          title: const Text('保存到哪个离线文件夹'),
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
      if (chosen == null || !mounted) return;
      folderId = chosen;
    }

    try {
      final added = await ref
          .read(hybridControllerProvider.notifier)
          .enqueueLanLibraryOffline(item, folderId: folderId.isEmpty ? null : folderId);
      if (!mounted) return;
      showCupertinoDialog(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: Text(added > 0 ? '已开始高速缓存到手机' : '已在离线队列中'),
          content: Text(
            added > 0
                ? '已将「${item.title}」的 $added 个章节加入离线缓存队列（直走局域网高速传输，可在「本地书单 → 已下载漫画」查看进度）。'
                : '该作品章节正在队列或已加入下载任务。',
          ),
          actions: [CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx))],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showCupertinoDialog(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: const Text('缓存失败'),
          content: Text('$e'.replaceFirst('Exception: ', '')),
          actions: [CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx))],
        ),
      );
    }
  }

  Future<void> _openLanLocalItem(LocalLibraryItem item) async {
    if (item.format == 'pdf') {
      showCupertinoDialog(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: Text(item.title),
          content: const Text('该本地项目为 PDF 文档，请通过 Web 端在线预览或导出。'),
          actions: [CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx))],
        ),
      );
      return;
    }
    final lan = ref.read(hybridControllerProvider.notifier).lanSource;
    final eps = await lan.getLocalEpisodes(item.albumId);
    if (!mounted || eps.isEmpty) return;
    final isNumericId = RegExp(r'^\d+$').hasMatch(item.albumId);
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(item.title),
        message: Text('${eps.length} 话 · ${(item.sizeBytes / 1024 / 1024).toStringAsFixed(1)} MB'),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () {
              Navigator.pop(ctx);
              _cacheLanItemOffline(item);
            },
            child: const Text('缓存到手机离线（局域网高速）'),
          ),
          if (isNumericId)
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                openAlbumDetailScreen(context, item.albumId);
              },
              child: const Text('查看在线作品详情'),
            ),
          for (final ep in eps)
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                openReaderScreen(
                  context,
                  albumId: item.albumId,
                  photoId: ep.photoId,
                  title: item.title,
                  source: 'local',
                  coverUrl: item.coverUrl,
                  episodes: eps,
                );
              },
              child: Text(
                eps.length == 1
                    ? '立即阅读 (${ep.name.isEmpty ? "第 ${ep.index} 话" : ep.name})'
                    : (ep.name.isEmpty ? '阅读第 ${ep.index} 话' : '阅读 · ${ep.name}'),
              ),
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

  void _syncDownloadPolling(List<ServerDownloadTask> list) {
    final hasActive = list.any((t) => t.status == 'running' || t.status == 'pending');
    if (hasActive && _tab == 'downloads' && ref.read(hybridControllerProvider).activeMode == ActiveMode.lanServer) {
      _dlPollTimer ??= Timer.periodic(const Duration(milliseconds: 2500), (_) {
        if (!mounted || _tab != 'downloads') {
          _dlPollTimer?.cancel();
          _dlPollTimer = null;
          return;
        }
        _loadDownloads(silent: true);
      });
    } else {
      _dlPollTimer?.cancel();
      _dlPollTimer = null;
    }
  }

  Future<void> _loadDownloads({bool silent = false}) async {
    if (ref.read(hybridControllerProvider).activeMode != ActiveMode.lanServer) return;
    if (!silent) setState(() => _dlLoading = true);
    try {
      final lan = ref.read(hybridControllerProvider.notifier).lanSource;
      final list = await lan.listServerDownloads();
      if (mounted) {
        setState(() => _dlTasks = list);
        _syncDownloadPolling(list);
      }
    } catch (_) {
    } finally {
      if (mounted && !silent) setState(() => _dlLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<HybridState>(hybridControllerProvider, (prev, next) {
      final wasLoggedIn = prev?.account.isLoggedIn ?? false;
      final isLoggedIn = next.account.isLoggedIn;
      final modeChanged = prev != null && prev.activeMode != next.activeMode;

      if (!wasLoggedIn && isLoggedIn) {
        _favCache.clear();
        setState(() {
          _folderId = '0';
          _page = 1;
          _favError = null;
        });
        _loadFavorites(forceRefresh: true);
      } else if (wasLoggedIn && !isLoggedIn) {
        _favCache.clear();
        setState(() {
          _favResult = null;
          _folders = const [];
          _folderId = '0';
          _page = 1;
          _favError = null;
        });
      } else if (modeChanged) {
        _favCache.clear();
        if (isLoggedIn) {
          setState(() {
            _folderId = '0';
            _page = 1;
          });
          _loadFavorites(forceRefresh: true);
        }
        if (_tab == 'shelves') {
          _loadShelves();
        }
      }
    });

    final activeMode = ref.watch(hybridControllerProvider.select((s) => s.activeMode));
    final account = ref.watch(hybridControllerProvider.select((s) => s.account));
    final history = ref.watch(hybridControllerProvider.select((s) => s.history));
    final bookmarks = ref.watch(hybridControllerProvider.select((s) => s.bookmarks));
    final tracked = ref.watch(hybridControllerProvider.select((s) => s.tracked));
    final trackedUpdates = tracked.where((t) => t.hasUpdate).length;
    final isLan = activeMode == ActiveMode.lanServer;
    final tabOptions = [
      (value: 'fav', label: '云端收藏'),
      (value: 'shelves', label: '本地书单'),
      (value: 'tracked', label: trackedUpdates > 0 ? '追漫 ($trackedUpdates)' : '追漫'),
      (value: 'bookmarks', label: '书签'),
      (value: 'history', label: '阅读历史'),
      if (isLan) (value: 'lan_lib', label: '电脑书库'),
      if (isLan) (value: 'downloads', label: '下载队列'),
    ];
    final currentTab = tabOptions.any((t) => t.value == _tab) ? _tab : 'fav';

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: CustomScrollView(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          CupertinoSliverNavigationBar(
            largeTitle: const Text('书架'),
            backgroundColor: LiquidTokens.tintedGlassFill(context),
            border: Border(bottom: BorderSide(color: LiquidTokens.separator(context), width: 0.5)),
          ),
          CupertinoSliverRefreshControl(
            onRefresh: () async {
              if (currentTab == 'fav') {
                await _loadFavorites(forceRefresh: true);
              } else if (currentTab == 'shelves') {
                await Future.wait([
                  _loadShelves(),
                  ref.read(hybridControllerProvider.notifier).refreshOfflineState(),
                ]);
              } else if (currentTab == 'lan_lib') {
                await _loadLanLibrary(scan: true);
              } else if (currentTab == 'downloads') {
                await _loadDownloads();
              }
            },
          ),
          SliverToBoxAdapter(
            child: SizedBox(
              height: 54,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                itemCount: tabOptions.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (ctx, i) {
                  final opt = tabOptions[i];
                  return _FolderPill(
                    label: opt.label,
                    active: currentTab == opt.value,
                    onTap: () {
                      setState(() => _tab = opt.value);
                      if (opt.value != 'downloads') {
                        _dlPollTimer?.cancel();
                        _dlPollTimer = null;
                      }
                      if (opt.value == 'fav' && _favResult == null) _loadFavorites();
                      if (opt.value == 'shelves') {
                        _loadShelves();
                        ref.read(hybridControllerProvider.notifier).refreshOfflineState();
                      }
                      if (opt.value == 'lan_lib') _loadLanLibrary();
                      if (opt.value == 'downloads') _loadDownloads();
                    },
                  );
                },
              ),
            ),
          ),
          if (currentTab == 'fav') ..._buildFavorites(context, account)
          else if (currentTab == 'shelves') ..._buildShelves(context)
          else if (currentTab == 'tracked') ..._buildTracked(context, tracked)
          else if (currentTab == 'bookmarks') ..._buildBookmarks(context, bookmarks)
          else if (currentTab == 'history') ..._buildHistory(context, history)
          else if (currentTab == 'lan_lib') ..._buildLanLibrary(context)
          else ..._buildDownloads(context),
          const SliverToBoxAdapter(child: SizedBox(height: 112)),
        ],
      ),
    );
  }

  List<Widget> _buildFavorites(BuildContext context, UserAccountStatus account) {
    if (!account.isLoggedIn) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: LiquidSolidCard(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      CupertinoIcons.heart_circle_fill,
                      size: 48,
                      color: LiquidTokens.accentStrong(context),
                    ),
                    const SizedBox(height: 12),
                    const Text('登录后同步云端收藏', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    Text(
                      '无论处于局域网还是外出直连模式，均可直接登录 JM 账号浏览与管理收藏夹。',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
                    ),
                    const SizedBox(height: 18),
                    LiquidSpringControl(
                      onTap: () async {
                        final ok = await showAccountLoginSheet(context, ref);
                        if (ok) _loadFavorites();
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
                        decoration: BoxDecoration(
                          color: LiquidTokens.scene(context),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text(
                          '立即登录',
                          style: TextStyle(color: CupertinoColors.white, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ];
    }

    final folders = _folders.isNotEmpty ? _folders : (_favResult?.folders ?? const <FavoriteFolder>[]);
    final albums = _favResult?.albums ?? const <ComicSummary>[];
    final crossCount = MediaQuery.of(context).size.width >= 680 ? 3 : 2;

    return [
      if (folders.isNotEmpty)
        SliverToBoxAdapter(
          child: SizedBox(
            height: 38,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                _FolderPill(
                  label: '全部',
                  active: _folderId == '0',
                  onTap: () {
                    setState(() {
                      _folderId = '0';
                      _page = 1;
                    });
                    _loadFavorites();
                  },
                ),
                for (final f in folders) ...[
                  const SizedBox(width: 8),
                  _FolderPill(
                    label: f.name,
                    active: _folderId == f.folderId,
                    onTap: () {
                      setState(() {
                        _folderId = f.folderId;
                        _page = 1;
                      });
                      _loadFavorites();
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
      if (folders.isNotEmpty) const SliverToBoxAdapter(child: SizedBox(height: 12)),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          child: LiquidSegmentedPill<String>(
            value: _orderBy,
            items: const [
              (value: 'mr', label: '收藏时间'),
              (value: 'mp', label: '更新时间'),
            ],
            onChanged: (v) {
              setState(() {
                _orderBy = v;
                _page = 1;
              });
              _loadFavorites();
            },
          ),
        ),
      ),
      if (_favLoading)
        const SkeletonGridSliver(count: 6)
      else if (_favError != null)
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('加载收藏失败：$_favError'),
                const SizedBox(height: 12),
                CupertinoButton.filled(
                  onPressed: () => _loadFavorites(forceRefresh: true),
                  child: const Text('重试'),
                ),
              ],
            ),
          ),
        )
      else if (albums.isEmpty)
        const SliverFillRemaining(
          hasScrollBody: false,
          child: Center(child: Text('收藏夹暂无漫画')),
        )
      else ...[
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: crossCount,
              mainAxisSpacing: 14,
              crossAxisSpacing: 12,
              childAspectRatio: 0.60,
            ),
            delegate: SliverChildBuilderDelegate(
              (ctx, idx) {
                final a = albums[idx];
                return ModernComicCard(
                  album: a,
                  onTap: () => openAlbumDetailScreen(context, a.albumId),
                );
              },
              childCount: albums.length,
            ),
          ),
        ),
        if ((_favResult?.pageCount ?? 1) > 1)
          SliverToBoxAdapter(
            child: LiquidPaginationBar(
              page: _page,
              pageCount: _favResult!.pageCount,
              onPageChange: (nextPage) {
                setState(() => _page = nextPage);
                _loadFavorites();
              },
            ),
          ),
      ],
    ];
  }

  Future<void> _confirmClearHistory() async {
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('清空全部阅读历史'),
        content: const Text('确认清空全部阅读历史记录？此操作不可撤销。'),
        actions: [
          CupertinoDialogAction(
            child: const Text('取消'),
            onPressed: () => Navigator.pop(ctx, false),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            child: const Text('清空'),
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(hybridControllerProvider.notifier).clearHistory();
    }
  }

  List<Widget> _buildHistory(BuildContext context, List<HistoryRecord> history) {
    if (history.isEmpty) {
      return const [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(child: Text('暂无阅读历史')),
        ),
      ];
    }

    final ctrl = ref.read(hybridControllerProvider.notifier);
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '最近阅读 ${history.length} 条',
                style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
              ),
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                onPressed: _confirmClearHistory,
                child: const Text(
                  '清空全部',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: CupertinoColors.systemRed,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverList(
          delegate: SliverChildBuilderDelegate(
            (ctx, idx) {
              final h = history[idx];
              final pct = h.totalPages > 0 ? ((h.pageIndex + 1) / h.totalPages).clamp(0.0, 1.0) : 0.0;
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: LiquidSpringControl(
                  onTap: () {
                    if (h.source == 'offline' && !RegExp(r'^\d+$').hasMatch(h.albumId)) {
                      openReaderScreen(
                        context,
                        albumId: h.albumId,
                        photoId: h.photoId,
                        title: h.title,
                        source: 'offline',
                        coverUrl: h.coverUrl,
                        initialPage: h.pageIndex,
                      );
                    } else {
                      openAlbumDetailScreen(context, h.albumId);
                    }
                  },
                  child: LiquidSolidCard(
                    borderRadius: 22,
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        ModernCoverImage(coverUrl: h.coverUrl, width: 56, height: 74, borderRadius: 12),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                h.title.isEmpty ? 'JM${h.albumId}' : h.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${h.source == 'local' ? '本地 · ' : ''}读至第 ${h.pageIndex + 1} / ${h.totalPages} 页',
                                style: TextStyle(fontSize: 12, color: LiquidTokens.muted(ctx)),
                              ),
                              const SizedBox(height: 7),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(999),
                                child: Container(
                                  height: 5,
                                  color: LiquidTokens.elevated(ctx),
                                  alignment: Alignment.centerLeft,
                                  child: FractionallySizedBox(
                                    widthFactor: pct,
                                    child: Container(color: LiquidTokens.accentStrong(ctx)),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => openReaderScreen(
                            context,
                            albumId: h.albumId,
                            photoId: h.photoId,
                            title: h.title,
                            source: h.source,
                            coverUrl: h.coverUrl,
                            initialPage: h.pageIndex,
                          ),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                            decoration: BoxDecoration(
                              color: LiquidTokens.scene(ctx),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: const Text(
                              '续读',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: CupertinoColors.white,
                              ),
                            ),
                          ),
                        ),
                        CupertinoButton(
                          padding: const EdgeInsets.only(left: 6, right: 2),
                          onPressed: () => ctrl.deleteHistoryItem(h.albumId),
                          child: const Icon(
                            CupertinoIcons.trash,
                            size: 17,
                            color: CupertinoColors.systemRed,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
            childCount: history.length,
          ),
        ),
      ),
    ];
  }

  Future<void> _checkAllTrackedUpdates() async {
    if (_checkingTracked) return;
    setState(() => _checkingTracked = true);
    try {
      final res = await ref.read(hybridControllerProvider.notifier).checkTrackedUpdates();
      if (!mounted) return;
      showCupertinoDialog(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: const Text('更新检查完成'),
          content: Text(
            res.updates > 0
                ? '已检查 ${res.checked} 部漫画，发现 ${res.updates} 部有新章节！'
                : '已检查 ${res.checked} 部漫画，暂无新章节。',
          ),
          actions: [CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx))],
        ),
      );
    } catch (e) {
      if (mounted) {
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: const Text('检查失败'),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx))],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _checkingTracked = false);
    }
  }

  List<Widget> _buildTracked(BuildContext context, List<TrackedComicRecord> tracked) {
    final ctrl = ref.read(hybridControllerProvider.notifier);
    if (tracked.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28),
              child: Text(
                '暂无追漫追踪\n在任意漫画详情页右上角点击「追漫」，即可在此集中检测新章节',
                textAlign: TextAlign.center,
                style: TextStyle(color: LiquidTokens.muted(context), fontSize: 13.5, height: 1.5),
              ),
            ),
          ),
        ),
      ];
    }

    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '共追踪 ${tracked.length} 部连载作品',
                style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
              ),
              LiquidSpringControl(
                onTap: _checkingTracked ? null : _checkAllTrackedUpdates,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  decoration: BoxDecoration(
                    color: LiquidTokens.scene(context),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_checkingTracked)
                        const CupertinoActivityIndicator(radius: 7, color: CupertinoColors.white)
                      else
                        const Icon(CupertinoIcons.refresh, size: 14, color: CupertinoColors.white),
                      const SizedBox(width: 6),
                      Text(
                        _checkingTracked ? '检查中...' : '检查全部更新',
                        style: const TextStyle(
                          color: CupertinoColors.white,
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
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverList.builder(
          itemCount: tracked.length,
          itemBuilder: (ctx, idx) {
            final t = tracked[idx];
            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: LiquidSpringControl(
                onTap: () => openAlbumDetailScreen(context, t.albumId),
                child: LiquidSolidCard(
                  borderRadius: 20,
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      ModernCoverImage(coverUrl: t.coverUrl, width: 48, height: 64, borderRadius: 10),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    t.title.isEmpty ? 'JM${t.albumId}' : t.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                                  ),
                                ),
                                if (t.hasUpdate)
                                  Container(
                                    margin: const EdgeInsets.only(left: 6),
                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: CupertinoColors.systemRed,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: const Text(
                                      'NEW',
                                      style: TextStyle(
                                        color: CupertinoColors.white,
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'JM${t.albumId} · 已记录 ${t.knownChapterCount} 话',
                              style: TextStyle(fontSize: 12, color: LiquidTokens.muted(ctx)),
                            ),
                          ],
                        ),
                      ),
                      if (t.hasUpdate)
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          onPressed: () => ctrl.ackTrackedUpdate(
                            t.albumId,
                            knownChapterCount: t.remoteChapterCount > 0 ? t.remoteChapterCount : null,
                            latestPhotoId: t.latestPhotoId,
                          ),
                          child: Icon(
                            CupertinoIcons.checkmark_circle,
                            size: 20,
                            color: LiquidTokens.accentStrong(ctx),
                          ),
                        ),
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        onPressed: () => ctrl.untrackComic(t.albumId),
                        child: const Icon(CupertinoIcons.trash, size: 18, color: CupertinoColors.systemRed),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ];
  }

  Future<void> _editBookmarkNote(BookmarkRecord b) async {
    final ctrl = TextEditingController(text: b.note);
    final nextNote = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('编辑书签备注'),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: CupertinoTextField(
            controller: ctrl,
            placeholder: '输入备注说明（留空清除）',
            autofocus: true,
          ),
        ),
        actions: [
          CupertinoDialogAction(child: const Text('取消'), onPressed: () => Navigator.pop(ctx)),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    Future<void>.delayed(const Duration(milliseconds: 300), ctrl.dispose);
    if (nextNote == null) return;
    await ref.read(hybridControllerProvider.notifier).toggleBookmark(
          albumId: b.albumId,
          photoId: b.photoId,
          source: b.source,
          title: b.title,
          chapterTitle: b.chapterTitle,
          coverUrl: b.coverUrl,
          pageIndex: b.pageIndex,
          note: nextNote,
        );
  }

  List<Widget> _buildBookmarks(BuildContext context, List<BookmarkRecord> bookmarks) {
    if (bookmarks.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Text(
              '暂无阅读书签，可在阅读器右上角点击书签图标添加',
              style: TextStyle(color: LiquidTokens.muted(context), fontSize: 13.5),
            ),
          ),
        ),
      ];
    }
    return [
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverList.builder(
          itemCount: bookmarks.length,
          itemBuilder: (ctx, idx) {
            final b = bookmarks[idx];
            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: LiquidSpringControl(
                onTap: () => openReaderScreen(
                  context,
                  albumId: b.albumId,
                  photoId: b.photoId,
                  title: b.title,
                  source: b.source,
                  coverUrl: b.coverUrl,
                  initialPage: b.pageIndex,
                ),
                child: LiquidSolidCard(
                  borderRadius: 20,
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      ModernCoverImage(coverUrl: b.coverUrl, width: 48, height: 64, borderRadius: 10),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              b.title.isEmpty ? 'JM${b.albumId}' : b.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '${b.chapterTitle.isNotEmpty ? '${b.chapterTitle} · ' : ''}第 ${b.pageIndex + 1} 页',
                              style: TextStyle(fontSize: 12, color: LiquidTokens.muted(ctx)),
                            ),
                            if (b.note.isNotEmpty) ...[
                              const SizedBox(height: 3),
                              Text(
                                '备注：${b.note}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: LiquidTokens.ink(ctx)),
                              ),
                            ],
                          ],
                        ),
                      ),
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        onPressed: () => _editBookmarkNote(b),
                        child: Icon(CupertinoIcons.pencil, size: 17, color: LiquidTokens.accentStrong(ctx)),
                      ),
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        onPressed: () => ref.read(hybridControllerProvider.notifier).toggleBookmark(
                              albumId: b.albumId,
                              photoId: b.photoId,
                              source: b.source,
                              title: b.title,
                              pageIndex: b.pageIndex,
                            ),
                        child: const Icon(CupertinoIcons.trash, size: 18, color: CupertinoColors.systemRed),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ];
  }

  Future<void> _importOfflineArchives() async {
    FilePickerResult? picked;
    try {
      picked = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: true,
        withData: false,
      );
    } catch (e) {
      if (mounted) {
        await showCupertinoDialog<void>(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: const Text('无法打开文件选择器'),
            content: Text('$e'),
            actions: [CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx))],
          ),
        );
      }
      return;
    }

    if (picked == null || picked.files.isEmpty || !mounted) return;

    final selectedFiles = picked.files;
    final targetFolderId = (_offlineFolderId != 'all' && _offlineFolderId.isNotEmpty) ? _offlineFolderId : '';
    final statusText = ValueNotifier<String>('准备导入 ${selectedFiles.length} 个文件...');
    var dialogOpen = true;

    showCupertinoDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dctx) => CupertinoAlertDialog(
        title: const Text('正在导入本地漫画'),
        content: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CupertinoActivityIndicator(radius: 12),
              const SizedBox(height: 10),
              ValueListenableBuilder<String>(
                valueListenable: statusText,
                builder: (_, text, __) => Text(
                  text,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            ],
          ),
        ),
      ),
    ).then((_) => dialogOpen = false);

    final ctrl = ref.read(hybridControllerProvider.notifier);
    final imported = <ImportArchiveResult>[];
    final failures = <String>[];

    try {
      for (var i = 0; i < selectedFiles.length; i++) {
        final pf = selectedFiles[i];
        statusText.value = '(${i + 1}/${selectedFiles.length}) ${pf.name}';
        final rawPath = pf.path ?? '';
        if (!isSupportedImportArchiveName(pf.name) && !isSupportedImportArchiveName(rawPath)) {
          failures.add('${pf.name}：仅支持 .zip / .cbz 格式，暂不支持 .rar / .7z / .pdf');
          continue;
        }
        if (rawPath.isEmpty) {
          failures.add('${pf.name}：无法获取本地文件路径');
          continue;
        }
        try {
          final res = await ctrl.importOfflineArchive(
            archivePath: rawPath,
            fileName: pf.name,
            folderId: targetFolderId,
          );
          imported.add(res);
        } catch (e) {
          failures.add('${pf.name}：${'$e'.replaceFirst('FormatException: ', '').replaceFirst('Exception: ', '')}');
        }
      }
    } finally {
      statusText.dispose();
      try {
        await FilePicker.platform.clearTemporaryFiles();
      } catch (_) {}
      if (dialogOpen && mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
    }

    if (!mounted) return;
    final totalChapters = imported.fold<int>(0, (s, r) => s + r.chapterCount);
    final totalPages = imported.fold<int>(0, (s, r) => s + r.totalPages);
    final lines = <String>[
      if (imported.isNotEmpty) '成功导入 ${imported.length} 本（共 $totalChapters 话 · $totalPages 页）',
      if (failures.isNotEmpty) ...['', '未导入 (${failures.length})：', ...failures],
    ];
    await showCupertinoDialog<void>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(failures.isEmpty ? '导入完成' : (imported.isEmpty ? '导入失败' : '部分导入成功')),
        content: Text(lines.join('\n')),
        actions: [CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx))],
      ),
    );
  }

  Future<void> _openExportOfflineSheet(OfflineAlbumGroup group) async {
    final choice = await showCupertinoModalPopup<({String format, String mode})>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text('导出「${group.title}」'),
        message: const Text('采用无压缩快速打包（ZIP_STORED），保留页序与元信息'),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx, (format: 'cbz', mode: 'share')),
            child: const Text('分享导出 .cbz（漫画归档，推荐）'),
          ),
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx, (format: 'zip', mode: 'share')),
            child: const Text('分享导出 .zip（通用压缩包）'),
          ),
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx, (format: 'cbz', mode: 'save')),
            child: const Text('保存到手机目录 (.cbz)'),
          ),
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx, (format: 'zip', mode: 'save')),
            child: const Text('保存到手机目录 (.zip)'),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          isDefaultAction: true,
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
      ),
    );
    if (choice == null || !mounted) return;
    await _runExportOfflineAlbum(group, format: choice.format, mode: choice.mode);
  }

  Future<void> _runExportOfflineAlbum(
    OfflineAlbumGroup group, {
    required String format,
    required String mode,
  }) async {
    var dialogOpen = true;
    showCupertinoDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dctx) => CupertinoAlertDialog(
        title: const Text('正在打包漫画归档'),
        content: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CupertinoActivityIndicator(radius: 12),
              const SizedBox(height: 10),
              Text(
                '${group.title} (${group.totalPages} 页)',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12.5),
              ),
            ],
          ),
        ),
      ),
    ).then((_) => dialogOpen = false);

    File? tempArchive;
    try {
      final exported = await ref
          .read(hybridControllerProvider.notifier)
          .exportOfflineAlbumToTempArchive(albumId: group.albumId, format: format);
      tempArchive = exported.file;

      if (dialogOpen && mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        dialogOpen = false;
      }
      if (!mounted) return;

      if (mode == 'share') {
        final box = context.findRenderObject() as RenderBox?;
        final origin = (box != null && box.hasSize) ? box.localToGlobal(Offset.zero) & box.size : null;
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(exported.file.path)],
            text: group.title,
            sharePositionOrigin: origin,
          ),
        );
      } else {
        final bytes = await exported.file.readAsBytes();
        final savedPath = await FilePicker.platform.saveFile(
          dialogTitle: '保存漫画归档',
          fileName: exported.fileName,
          bytes: bytes,
        );
        if (savedPath != null && mounted) {
          await showCupertinoDialog<void>(
            context: context,
            builder: (ctx) => CupertinoAlertDialog(
              title: const Text('导出成功'),
              content: Text('已保存为 ${exported.fileName}'),
              actions: [CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx))],
            ),
          );
        }
      }
    } catch (e) {
      if (dialogOpen && mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        dialogOpen = false;
      }
      if (mounted) {
        await showCupertinoDialog<void>(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: const Text('导出失败'),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx))],
          ),
        );
      }
    } finally {
      if (dialogOpen && mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      if (tempArchive != null && await tempArchive.exists()) {
        try {
          await tempArchive.delete();
        } catch (_) {}
      }
    }
  }

  Future<void> _openOfflineAlbumSheet(OfflineAlbumGroup initialGroup) async {
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (popupCtx) => Consumer(
        builder: (sheetCtx, sheetRef, _) {
          final albums = sheetRef.watch(hybridControllerProvider.select((s) => s.offlineAlbums));
          final folders = sheetRef.watch(hybridControllerProvider.select((s) => s.offlineFolders));
          final history = sheetRef.watch(hybridControllerProvider.select((s) => s.history));
          final ctrl = sheetRef.read(hybridControllerProvider.notifier);

          OfflineAlbumGroup? currentGroup;
          for (final g in albums) {
            if (g.albumId == initialGroup.albumId) {
              currentGroup = g;
              break;
            }
          }
          if (currentGroup == null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (popupCtx.mounted) Navigator.of(popupCtx).maybePop();
            });
            return const SizedBox.shrink();
          }
          final g = currentGroup;

          String folderName = '未分类';
          for (final f in folders) {
            if (f.folderId == g.folderId) {
              folderName = f.name;
              break;
            }
          }

          HistoryRecord? historyMatch;
          for (final h in history) {
            if (h.albumId == g.albumId) {
              historyMatch = h;
              break;
            }
          }
          OfflineChapterMeta? resumeChapter;
          if (historyMatch != null) {
            for (final c in g.chapters) {
              if (c.photoId == historyMatch.photoId) {
                resumeChapter = c;
                break;
              }
            }
          }
          resumeChapter ??= g.chapters.isNotEmpty ? g.chapters.first : null;

          final isJmOnlineAlbum = RegExp(r'^\d+$').hasMatch(g.albumId);
          final readerCoverUrl = g.coverUrl.isNotEmpty
              ? g.coverUrl
              : (g.localCoverPath.isNotEmpty ? 'file://${g.localCoverPath}' : '');

          final episodes = g.chapters
              .asMap()
              .entries
              .map(
                (e) => ComicEpisode(
                  photoId: e.value.photoId,
                  index: e.value.chapterIndex > 0 ? e.value.chapterIndex : e.key + 1,
                  name: e.value.chapterTitle,
                ),
              )
              .toList();

          return ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
            child: LiquidGlassSurface(
              variant: LiquidGlassVariant.tinted,
              borderRadius: LiquidTokens.radiusSheet,
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
              child: SafeArea(
                top: false,
                child: SizedBox(
                  height: MediaQuery.of(sheetCtx).size.height * 0.72,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color: LiquidTokens.separator(sheetCtx),
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ModernCoverImage(
                            coverUrl: g.coverUrl,
                            localPath: g.localCoverPath,
                            width: 64,
                            height: 86,
                            borderRadius: 12,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  g.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  [
                                    if (g.author.isNotEmpty) g.author,
                                    '${g.chapters.length} 话 · ${g.totalPages} 页',
                                    '文件夹：$folderName',
                                  ].join(' · '),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12, color: LiquidTokens.muted(sheetCtx)),
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    GestureDetector(
                                      onTap: () => _pickMoveOfflineFolder(g.albumId, g.folderId),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                        decoration: BoxDecoration(
                                          color: LiquidTokens.accentSoft(sheetCtx),
                                          borderRadius: BorderRadius.circular(999),
                                        ),
                                        child: Text(
                                          '移动文件夹',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: LiquidTokens.accentStrong(sheetCtx),
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (g.chapters.isNotEmpty)
                                      GestureDetector(
                                        onTap: () {
                                          Navigator.pop(popupCtx);
                                          _openExportOfflineSheet(g);
                                        },
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                          decoration: BoxDecoration(
                                            color: LiquidTokens.solid(sheetCtx),
                                            borderRadius: BorderRadius.circular(999),
                                            border: Border.all(color: LiquidTokens.separator(sheetCtx)),
                                          ),
                                          child: Text(
                                            '导出归档',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                              color: LiquidTokens.ink(sheetCtx),
                                            ),
                                          ),
                                        ),
                                      ),
                                    if (isJmOnlineAlbum)
                                      GestureDetector(
                                        onTap: () {
                                          Navigator.pop(popupCtx);
                                          openAlbumDetailScreen(context, g.albumId);
                                        },
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                          decoration: BoxDecoration(
                                            color: LiquidTokens.solid(sheetCtx),
                                            borderRadius: BorderRadius.circular(999),
                                            border: Border.all(color: LiquidTokens.separator(sheetCtx)),
                                          ),
                                          child: Text(
                                            '在线详情',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                              color: LiquidTokens.ink(sheetCtx),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      if (resumeChapter != null) ...[
                        const SizedBox(height: 12),
                        LiquidSpringControl(
                          onTap: () {
                            final target = resumeChapter!;
                            final startPage = (historyMatch != null && historyMatch.photoId == target.photoId)
                                ? historyMatch.pageIndex
                                : 0;
                            Navigator.pop(popupCtx);
                            openReaderScreen(
                              context,
                              albumId: g.albumId,
                              photoId: target.photoId,
                              title: g.title,
                              source: 'offline',
                              coverUrl: readerCoverUrl,
                              initialPage: startPage,
                              episodes: episodes,
                            );
                          },
                          child: Container(
                            height: 42,
                            decoration: BoxDecoration(
                              color: LiquidTokens.scene(sheetCtx),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              historyMatch != null && historyMatch.photoId == resumeChapter.photoId
                                  ? '继续离线阅读（第 ${historyMatch.pageIndex + 1} 页）'
                                  : '开始离线阅读',
                              style: const TextStyle(
                                color: CupertinoColors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Expanded(
                        child: ListView(
                          physics: const BouncingScrollPhysics(),
                          children: [
                            if (g.tasks.isNotEmpty) ...[
                              Text(
                                '下载任务 (${g.tasks.length})',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: LiquidTokens.muted(sheetCtx),
                                ),
                              ),
                              const SizedBox(height: 6),
                              LiquidSolidCard(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                child: Column(
                                  children: [
                                    for (final t in g.tasks)
                                      _OfflineTaskTile(
                                        task: t,
                                        compact: true,
                                        onPause: () => ctrl.pauseOfflineTask(t.taskId),
                                        onResume: () => ctrl.resumeOfflineTask(t.taskId),
                                        onCancel: () => ctrl.cancelOfflineTask(t.taskId),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 12),
                            ],
                            Text(
                              '已缓存章节 (${g.chapters.length})',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: LiquidTokens.muted(sheetCtx),
                              ),
                            ),
                            const SizedBox(height: 6),
                            if (g.chapters.isEmpty)
                              LiquidSolidCard(
                                padding: const EdgeInsets.all(16),
                                child: Center(
                                  child: Text(
                                    '章节正在下载中，完成后即可点击离线阅读',
                                    style: TextStyle(fontSize: 13, color: LiquidTokens.muted(sheetCtx)),
                                  ),
                                ),
                              )
                            else
                              LiquidSolidCard(
                                padding: EdgeInsets.zero,
                                child: Column(
                                  children: [
                                    for (int i = 0; i < g.chapters.length; i++) ...[
                                      CupertinoListTile(
                                        title: Text(
                                          g.chapters[i].chapterTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        subtitle: Text('${g.chapters[i].pageCount} 页 · 点击离线阅读'),
                                        trailing: CupertinoButton(
                                          padding: const EdgeInsets.symmetric(horizontal: 6),
                                          onPressed: () => ctrl.deleteOfflineChapter(g.chapters[i].photoId),
                                          child: const Icon(
                                            CupertinoIcons.trash,
                                            size: 17,
                                            color: CupertinoColors.systemRed,
                                          ),
                                        ),
                                        onTap: () {
                                          final ch = g.chapters[i];
                                          final startPage =
                                              (historyMatch != null && historyMatch.photoId == ch.photoId)
                                                  ? historyMatch.pageIndex
                                                  : 0;
                                          Navigator.pop(popupCtx);
                                          openReaderScreen(
                                            context,
                                            albumId: g.albumId,
                                            photoId: ch.photoId,
                                            title: g.title,
                                            source: 'offline',
                                            coverUrl: readerCoverUrl,
                                            initialPage: startPage,
                                            episodes: episodes,
                                          );
                                        },
                                      ),
                                      if (i < g.chapters.length - 1)
                                        Container(height: 0.7, color: LiquidTokens.separator(sheetCtx)),
                                    ],
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        onPressed: () async {
                          final ok = await showCupertinoDialog<bool>(
                            context: sheetCtx,
                            builder: (dctx) => CupertinoAlertDialog(
                              title: const Text('删除整本离线缓存'),
                              content: Text('确定删除「${g.title}」的所有本地缓存图片吗？'),
                              actions: [
                                CupertinoDialogAction(
                                  child: const Text('取消'),
                                  onPressed: () => Navigator.pop(dctx, false),
                                ),
                                CupertinoDialogAction(
                                  isDestructiveAction: true,
                                  onPressed: () => Navigator.pop(dctx, true),
                                  child: const Text('删除'),
                                ),
                              ],
                            ),
                          );
                          if (ok == true) {
                            await ctrl.deleteOfflineAlbum(g.albumId);
                          }
                        },
                        child: const Text(
                          '删除本作全部离线缓存',
                          style: TextStyle(color: CupertinoColors.systemRed, fontWeight: FontWeight.w600),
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
  }

  List<Widget> _buildShelves(BuildContext context) {
    final offlineAlbums = ref.watch(hybridControllerProvider.select((s) => s.offlineAlbums));
    final offlineFolders = ref.watch(hybridControllerProvider.select((s) => s.offlineFolders));
    final offlineTasks = ref.watch(hybridControllerProvider.select((s) => s.offlineTasks));
    final offlineReady = ref.watch(hybridControllerProvider.select((s) => s.offlineReady));

    final activeDownloadsCount = offlineTasks.where((t) => t.status.isActive).length;
    final downloadedLabel = activeDownloadsCount > 0
        ? '已下载 (${offlineAlbums.length} · 队列$activeDownloadsCount)'
        : '已下载漫画 (${offlineAlbums.length})';

    final headerSlivers = <Widget>[
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LiquidSegmentedPill<String>(
                value: _shelfSubTab,
                items: [
                  const (value: 'items', label: '书单条目'),
                  (value: 'downloaded', label: downloadedLabel),
                ],
                onChanged: (v) => setState(() => _shelfSubTab = v),
              ),
              const SizedBox(height: 6),
              Text(
                _shelfSubTab == 'items'
                    ? '仅保存作品 ID、标题与封面地址，不占用手机存储空间'
                    : '已下载到手机本地的漫画，支持文件夹归类、实时进度与断网阅读',
                style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(context)),
              ),
            ],
          ),
        ),
      ),
    ];

    if (_shelfSubTab == 'downloaded') {
      return [
        ...headerSlivers,
        ..._buildOfflineDownloaded(
          context,
          offlineAlbums: offlineAlbums,
          offlineFolders: offlineFolders,
          offlineTasks: offlineTasks,
          offlineReady: offlineReady,
        ),
      ];
    }

    if (_shelvesLoading) {
      return [
        ...headerSlivers,
        const SliverFillRemaining(child: Center(child: CupertinoActivityIndicator())),
      ];
    }
    final crossCount = MediaQuery.of(context).size.width >= 680 ? 3 : 2;
    final downloadedIds = offlineAlbums
        .where((g) => g.chapters.isNotEmpty)
        .map((g) => g.albumId)
        .toSet();
    LocalShelfModel? activeShelf;
    for (final s in _shelves) {
      if (s.shelfId == _selectedShelfId) {
        activeShelf = s;
        break;
      }
    }
    return [
      ...headerSlivers,
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 36,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (final s in _shelves) ...[
                        GestureDetector(
                          onLongPress: () => _openShelfManageSheet(s),
                          child: _FolderPill(
                            label: '${s.name} (${s.itemCount})',
                            active: s.shelfId == _selectedShelfId,
                            onTap: () async {
                              setState(() => _selectedShelfId = s.shelfId);
                              final items = await ref
                                  .read(hybridControllerProvider.notifier)
                                  .listShelfItems(s.shelfId);
                              if (mounted) setState(() => _shelfItems = items);
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                    ],
                  ),
                ),
              ),
              if (activeShelf != null)
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  onPressed: () => _openShelfManageSheet(activeShelf!),
                  child: Icon(CupertinoIcons.ellipsis_circle, size: 20, color: LiquidTokens.accentStrong(context)),
                ),
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                onPressed: _createShelf,
                child: const Text('+ 新建'),
              ),
            ],
          ),
        ),
      ),
      if (_shelves.isEmpty)
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Text('暂无书单条目，点击右上角「+ 新建」', style: TextStyle(color: LiquidTokens.muted(context))),
          ),
        )
      else if (_shelfItems.isEmpty)
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Text('该书单暂无作品，可在作品详情页加入本地书单', style: TextStyle(color: LiquidTokens.muted(context))),
          ),
        )
      else
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: crossCount,
              mainAxisSpacing: 14,
              crossAxisSpacing: 12,
              childAspectRatio: 0.60,
            ),
            delegate: SliverChildBuilderDelegate(
              (ctx, idx) {
                final it = _shelfItems[idx];
                final isDownloaded = downloadedIds.contains(it.albumId);
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    ModernComicCard(
                      badge: isDownloaded ? '已下载' : null,
                      album: ComicSummary(
                        albumId: it.albumId,
                        title: it.title,
                        author: it.author,
                        tags: it.tags,
                        coverUrl: it.coverUrl,
                      ),
                      onTap: () => openAlbumDetailScreen(context, it.albumId),
                    ),
                    Positioned(
                      top: 8,
                      left: 8,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () async {
                          await ref
                              .read(hybridControllerProvider.notifier)
                              .removeShelfItem(_selectedShelfId, it.albumId);
                          _loadShelves();
                        },
                        child: Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            color: CupertinoColors.black.withValues(alpha: 0.56),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(CupertinoIcons.xmark, size: 13, color: CupertinoColors.white),
                        ),
                      ),
                    ),
                  ],
                );
              },
              childCount: _shelfItems.length,
            ),
          ),
        ),
    ];
  }

  List<Widget> _buildOfflineDownloaded(
    BuildContext context, {
    required List<OfflineAlbumGroup> offlineAlbums,
    required List<OfflineFolderModel> offlineFolders,
    required List<OfflineDownloadTask> offlineTasks,
    required bool offlineReady,
  }) {
    if (!offlineReady) {
      return const [SliverFillRemaining(child: Center(child: CupertinoActivityIndicator()))];
    }

    final ctrl = ref.read(hybridControllerProvider.notifier);
    final crossCount = MediaQuery.of(context).size.width >= 680 ? 3 : 2;
    final incompleteTasks = offlineTasks.where((t) => t.status.isIncomplete).toList();
    final hasFinishedTasks = offlineTasks.any(
      (t) => t.status == OfflineTaskStatus.completed || t.status == OfflineTaskStatus.cancelled,
    );

    final validFolderId = _offlineFolderId == 'all' ||
            _offlineFolderId.isEmpty ||
            offlineFolders.any((f) => f.folderId == _offlineFolderId)
        ? _offlineFolderId
        : 'all';

    OfflineFolderModel? activeFolder;
    for (final f in offlineFolders) {
      if (f.folderId == validFolderId) {
        activeFolder = f;
        break;
      }
    }

    final uncategorizedCount = offlineAlbums.where((g) => g.folderId.isEmpty).length;
    final visibleAlbums = offlineAlbums.where((g) {
      if (validFolderId == 'all') return true;
      return g.folderId == validFolderId;
    }).toList();

    if (_offlineOrderBy == 'title') {
      visibleAlbums.sort((a, b) => a.title.compareTo(b.title));
    } else {
      visibleAlbums.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    }

    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 36,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      _FolderPill(
                        label: '全部 (${offlineAlbums.length})',
                        active: validFolderId == 'all',
                        onTap: () => setState(() => _offlineFolderId = 'all'),
                      ),
                      const SizedBox(width: 8),
                      _FolderPill(
                        label: '未分类 ($uncategorizedCount)',
                        active: validFolderId.isEmpty,
                        onTap: () => setState(() => _offlineFolderId = ''),
                      ),
                      for (final f in offlineFolders) ...[
                        const SizedBox(width: 8),
                        GestureDetector(
                          onLongPress: () => _openOfflineFolderManageSheet(f),
                          child: _FolderPill(
                            label: '${f.name} (${offlineAlbums.where((g) => g.folderId == f.folderId).length})',
                            active: validFolderId == f.folderId,
                            onTap: () => setState(() => _offlineFolderId = f.folderId),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (activeFolder != null)
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  onPressed: () => _openOfflineFolderManageSheet(activeFolder!),
                  child: Icon(CupertinoIcons.ellipsis_circle, size: 20, color: LiquidTokens.accentStrong(context)),
                ),
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                onPressed: _createOfflineFolder,
                child: const Text('+ 新建'),
              ),
            ],
          ),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: LiquidSegmentedPill<String>(
                  value: _offlineOrderBy,
                  items: const [
                    (value: 'recent', label: '最近缓存'),
                    (value: 'title', label: '作品名称'),
                  ],
                  onChanged: (v) => setState(() => _offlineOrderBy = v),
                ),
              ),
              const SizedBox(width: 8),
              LiquidSpringControl(
                onTap: _importOfflineArchives,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: LiquidTokens.accentSoft(context),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: LiquidTokens.accentStrong(context).withValues(alpha: 0.28),
                      width: 0.7,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        CupertinoIcons.tray_arrow_down,
                        size: 14,
                        color: LiquidTokens.accentStrong(context),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '导入 .zip/.cbz',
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
            ],
          ),
        ),
      ),
      if (incompleteTasks.isNotEmpty)
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          sliver: SliverToBoxAdapter(
            child: LiquidSolidCard(
              borderRadius: 20,
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '下载队列 (${incompleteTasks.length})',
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                      ),
                      if (hasFinishedTasks)
                        CupertinoButton(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(24, 24),
                          onPressed: ctrl.clearFinishedOfflineTasks,
                          child: const Text('清理已完成', style: TextStyle(fontSize: 12)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  for (final t in incompleteTasks)
                    _OfflineTaskTile(
                      task: t,
                      onPause: () => ctrl.pauseOfflineTask(t.taskId),
                      onResume: () => ctrl.resumeOfflineTask(t.taskId),
                      onCancel: () => ctrl.cancelOfflineTask(t.taskId),
                    ),
                ],
              ),
            ),
          ),
        ),
      if (visibleAlbums.isEmpty)
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Text(
                validFolderId == 'all'
                    ? '暂无已下载漫画，可在作品详情页点击「下载」，或点击「导入 .zip/.cbz」添加本地归档'
                    : '该文件夹暂无已下载漫画',
                textAlign: TextAlign.center,
                style: TextStyle(color: LiquidTokens.muted(context), fontSize: 13.5),
              ),
            ),
          ),
        )
      else
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: crossCount,
              mainAxisSpacing: 14,
              crossAxisSpacing: 12,
              childAspectRatio: 0.60,
            ),
            delegate: SliverChildBuilderDelegate(
              (ctx, idx) {
                final g = visibleAlbums[idx];
                return GestureDetector(
                  onLongPress: () => _pickMoveOfflineFolder(g.albumId, g.folderId),
                  child: ModernComicCard(
                    localCoverPath: g.localCoverPath,
                    badge: g.badgeText,
                    album: ComicSummary(
                      albumId: g.albumId,
                      title: g.title,
                      author: g.author.isNotEmpty ? g.author : '${g.chapters.length} 话',
                      coverUrl: g.coverUrl,
                    ),
                    onTap: () => _openOfflineAlbumSheet(g),
                  ),
                );
              },
              childCount: visibleAlbums.length,
            ),
          ),
        ),
    ];
  }

  List<Widget> _buildLanLibrary(BuildContext context) {
    if (_lanLibLoading) {
      return const [SliverFillRemaining(child: Center(child: CupertinoActivityIndicator()))];
    }
    if (_lanLibrary.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('服务端暂无已下载漫画', style: TextStyle(color: LiquidTokens.muted(context))),
                const SizedBox(height: 12),
                CupertinoButton.filled(
                  onPressed: () => _loadLanLibrary(scan: true),
                  child: const Text('扫描服务端目录'),
                ),
              ],
            ),
          ),
        ),
      ];
    }

    final q = _lanQuery.trim().toLowerCase();
    final filtered = _lanLibrary.where((it) {
      if (_lanFormat != 'all' && it.format != _lanFormat) return false;
      if (q.isEmpty) return true;
      return it.title.toLowerCase().contains(q) ||
          it.albumId.toLowerCase().contains(q) ||
          it.author.toLowerCase().contains(q) ||
          it.tags.any((t) => t.toLowerCase().contains(q));
    }).toList();

    if (_lanSort == 'size') {
      filtered.sort((a, b) => b.sizeBytes.compareTo(a.sizeBytes));
    } else if (_lanSort == 'pages') {
      filtered.sort((a, b) => b.pageCount.compareTo(a.pageCount));
    } else if (_lanSort == 'title') {
      filtered.sort((a, b) => a.title.compareTo(b.title));
    }

    final crossCount = MediaQuery.of(context).size.width >= 680 ? 3 : 2;
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: CupertinoSearchTextField(
                      controller: _lanSearchCtrl,
                      placeholder: '筛选电脑书库标题、作者或标签...',
                      onChanged: (v) => setState(() => _lanQuery = v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  LiquidSpringControl(
                    onTap: () => _loadLanLibrary(scan: true),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                      decoration: BoxDecoration(
                        color: LiquidTokens.scene(context),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: const Icon(CupertinoIcons.refresh, size: 16, color: CupertinoColors.white),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              SizedBox(
                height: 34,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final f in const [
                      (id: 'all', label: '全部格式'),
                      (id: 'folder', label: '文件夹'),
                      (id: 'zip', label: 'ZIP/CBZ'),
                    ]) ...[
                      _FolderPill(
                        label: f.label,
                        active: _lanFormat == f.id,
                        onTap: () => setState(() => _lanFormat = f.id),
                      ),
                      const SizedBox(width: 8),
                    ],
                    for (final s in const [
                      (id: 'default', label: '最新扫描'),
                      (id: 'size', label: '按体积'),
                      (id: 'pages', label: '按页数'),
                      (id: 'title', label: '按标题'),
                    ]) ...[
                      _FolderPill(
                        label: s.label,
                        active: _lanSort == s.id,
                        onTap: () => setState(() => _lanSort = s.id),
                      ),
                      const SizedBox(width: 8),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      if (filtered.isEmpty)
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Text('未找到匹配的电脑书库作品', style: TextStyle(color: LiquidTokens.muted(context))),
          ),
        )
      else
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: crossCount,
              mainAxisSpacing: 14,
              crossAxisSpacing: 12,
              childAspectRatio: 0.60,
            ),
            delegate: SliverChildBuilderDelegate(
              (ctx, idx) {
                final it = filtered[idx];
                return GestureDetector(
                  onLongPress: it.format == 'pdf' ? null : () => _cacheLanItemOffline(it),
                  child: ModernComicCard(
                    badge: it.format == 'zip' ? 'ZIP' : (it.format == 'pdf' ? 'PDF' : '${it.pageCount}P'),
                    album: ComicSummary(
                      albumId: it.albumId,
                      title: it.title,
                      author: it.author.isNotEmpty ? it.author : '${(it.sizeBytes / 1024 / 1024).toStringAsFixed(1)} MB',
                      tags: it.tags,
                      coverUrl: it.coverUrl,
                    ),
                    onTap: () => _openLanLocalItem(it),
                  ),
                );
              },
              childCount: filtered.length,
            ),
          ),
        ),
    ];
  }

  List<Widget> _buildDownloads(BuildContext context) {
    if (_dlLoading) {
      return const [SliverFillRemaining(child: Center(child: CupertinoActivityIndicator()))];
    }
    if (_dlTasks.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Text('服务端下载队列为空', style: TextStyle(color: LiquidTokens.muted(context))),
          ),
        ),
      ];
    }
    return [
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverList.builder(
          itemCount: _dlTasks.length,
          itemBuilder: (ctx, idx) {
            final t = _dlTasks[idx];
            final active = t.status == 'running' || t.status == 'pending';
            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: LiquidSolidCard(
                borderRadius: 20,
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t.title.isEmpty ? 'JM${t.albumId}' : t.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${t.status.toUpperCase()} · ${t.progress}% · ${t.completedCount}/${t.totalCount} 页',
                            style: TextStyle(fontSize: 12, color: LiquidTokens.muted(ctx)),
                          ),
                        ],
                      ),
                    ),
                    if (active)
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        onPressed: () async {
                          await ref.read(hybridControllerProvider.notifier).lanSource.cancelServerDownload(t.taskId);
                          _loadDownloads();
                        },
                        child: const Text('取消', style: TextStyle(fontSize: 13)),
                      )
                    else ...[
                      if (t.status == 'failed' || t.status == 'cancelled')
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          onPressed: () async {
                            await ref.read(hybridControllerProvider.notifier).lanSource.retryServerDownload(t.taskId);
                            _loadDownloads();
                          },
                          child: const Text('重试', style: TextStyle(fontSize: 13)),
                        ),
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        onPressed: () async {
                          await ref.read(hybridControllerProvider.notifier).lanSource.deleteServerDownload(t.taskId);
                          _loadDownloads();
                        },
                        child: const Icon(CupertinoIcons.trash, size: 17, color: CupertinoColors.systemRed),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    ];
  }
}

class _OfflineTaskTile extends StatelessWidget {
  final OfflineDownloadTask task;
  final bool compact;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onCancel;

  const _OfflineTaskTile({
    required this.task,
    this.compact = false,
    required this.onPause,
    required this.onResume,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final statusLabel = switch (task.status) {
      OfflineTaskStatus.running => task.totalPages > 0
          ? '下载中 · ${task.progressPercent}% (${task.completedPages}/${task.totalPages}页)'
          : '正在获取章节图片...',
      OfflineTaskStatus.queued => '排队等待中',
      OfflineTaskStatus.paused => task.totalPages > 0
          ? '已暂停 · ${task.completedPages}/${task.totalPages}页'
          : '已暂停',
      OfflineTaskStatus.failed => '失败: ${task.error ?? "网络异常"}',
      OfflineTaskStatus.completed => '已完成',
      OfflineTaskStatus.cancelled => '已取消',
    };

    return Padding(
      padding: EdgeInsets.only(bottom: compact ? 8 : 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      compact ? task.chapterTitle : '${task.albumTitle} · ${task.chapterTitle}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      statusLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: task.status == OfflineTaskStatus.failed
                            ? CupertinoColors.systemRed
                            : LiquidTokens.muted(context),
                      ),
                    ),
                  ],
                ),
              ),
              if (task.status.isActive)
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  minimumSize: const Size(28, 28),
                  onPressed: onPause,
                  child: const Text('暂停', style: TextStyle(fontSize: 12.5)),
                )
              else if (task.status == OfflineTaskStatus.paused || task.status == OfflineTaskStatus.failed)
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  minimumSize: const Size(28, 28),
                  onPressed: onResume,
                  child: Text(
                    task.status == OfflineTaskStatus.failed ? '重试' : '继续',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ),
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                minimumSize: const Size(28, 28),
                onPressed: onCancel,
                child: const Icon(CupertinoIcons.xmark_circle, size: 17, color: CupertinoColors.systemRed),
              ),
            ],
          ),
          const SizedBox(height: 5),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: Container(
              height: 4.5,
              color: LiquidTokens.elevated(context),
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: task.totalPages > 0 ? task.progress : (task.status == OfflineTaskStatus.running ? 0.08 : 0.0),
                child: Container(
                  color: task.status == OfflineTaskStatus.failed
                      ? CupertinoColors.systemRed
                      : LiquidTokens.accentStrong(context),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FolderPill extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _FolderPill({required this.label, required this.active, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return LiquidSpringControl(
      onTap: onTap,
      child: Container(
        height: 36,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: active ? LiquidTokens.scene(context) : LiquidTokens.solid(context),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: active ? LiquidTokens.scene(context) : LiquidTokens.separator(context),
          ),
        ),
        child: Text(
          label,
          textHeightBehavior: const TextHeightBehavior(
            applyHeightToFirstAscent: false,
            applyHeightToLastDescent: false,
          ),
          style: TextStyle(
            fontSize: 12.5,
            height: 1.1,
            fontWeight: FontWeight.w600,
            color: active ? CupertinoColors.white : LiquidTokens.muted(context),
          ),
        ),
      ),
    );
  }
}
