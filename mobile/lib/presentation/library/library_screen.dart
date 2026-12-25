import 'dart:async';
import 'dart:io';

import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/i18n/app_i18n.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../core/storage/swr_snapshot_store.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/repositories/offline_archive_helper.dart';
import '../../data/sources/comic_data_source.dart';
import '../novel/novel_detail_screen.dart';
import '../novel/novel_reader_screen.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/desktop_ui.dart';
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
  bool _favAuthExpired = false;

  final Map<String, FavoritePageResult> _favCache = {};
  int _favRequestSeq = 0;
  int _novelFavRequestSeq = 0;
  int _novelFavPageSize = 0;

  List<NovelSummaryModel> _novelFavs = const [];
  List<FavoriteFolder> _novelFolders = const [];
  int _novelFavTotal = 0;
  String _novelFolderId = '';
  String _novelOrder = 'mr';
  int _novelPage = 1;
  bool _novelFavLoading = false;
  String? _novelFavError;
  bool _novelFavAuthExpired = false;

  String _shelfSubTab = 'items'; // 'items' | 'downloaded'
  String _shelfTypeFilter = 'all'; // 'all' | 'comic' | 'novel'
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
  bool _syncingCloudTracked = false;
  bool _cloudTrackedLoading = false;
  final Set<String> _togglingCloudTrackedIds = <String>{};
  List<CloudTrackingItemModel> _cloudTracked = const [];
  int _cloudTrackedTotal = 0;

  List<ServerDownloadTask> _dlTasks = const [];
  bool _dlLoading = false;
  Timer? _dlPollTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (ref.read(hybridControllerProvider).favContentType == 'novel') {
        _loadNovelFavorites();
      } else {
        _loadFavorites();
      }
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

  String _swrScope(HybridState s) {
    final uid = s.account.isLoggedIn
        ? (s.account.uid.isNotEmpty ? s.account.uid : s.account.username)
        : '';
    return SwrSnapshotStore.scopeKey(s.activeMode.name, uid);
  }

  Future<void> _loadFavorites({bool forceRefresh = false}) async {
    if (!mounted) return;
    final hybrid = ref.read(hybridControllerProvider);
    if (!hybrid.account.isLoggedIn) return;
    final key = _favCacheKey(hybrid.activeMode);
    if (!forceRefresh && _favCache.containsKey(key)) {
      final cached = _favCache[key]!;
      if (!mounted) return;
      setState(() {
        _favResult = cached;
        if (cached.folders.isNotEmpty || _folderId == '0') {
          _folders = cached.folders;
        }
        _favLoading = false;
        _favError = null;
        _favAuthExpired = false;
      });
      return;
    }

    final reqId = ++_favRequestSeq;
    final scope = _swrScope(hybrid);
    final isDefaultFavFirstPage =
        _folderId == '0' && _orderBy == 'mr' && _page == 1 && !forceRefresh;
    var hydratedFromDisk = false;

    if (isDefaultFavFirstPage && _favResult == null) {
      try {
        final snap = await SwrSnapshotStore.instance.readJson(scope, SwrSnapshotStore.slotFavoritesDefault);
        if (snap != null && mounted && reqId == _favRequestSeq) {
          final ctrl = ref.read(hybridControllerProvider.notifier);
          final isLan = hybrid.activeMode == ActiveMode.lanServer;
          final String Function(String)? resolveCover = isLan ? (u) => ctrl.lanSource.resolveMediaUrl(u) : null;
          final token = ctrl.currentState.settings.panelToken;
          final Map<String, String> headers = isLan && token.isNotEmpty
              ? {'X-Panel-Token': token}
              : const <String, String>{};
          final restored = SwrSnapshotStore.favoritePageFromJson(
            snap,
            resolveCoverUrl: resolveCover,
            coverHeaders: headers,
          );
          if (restored.albums.isNotEmpty || restored.folders.isNotEmpty) {
            hydratedFromDisk = true;
            setState(() {
              _favResult = restored;
              if (restored.folders.isNotEmpty) _folders = restored.folders;
              _favLoading = false;
              _favError = null;
              _favAuthExpired = false;
            });
          }
        }
      } catch (_) {}
    }

    if (mounted && reqId == _favRequestSeq && !hydratedFromDisk) {
      setState(() {
        _favLoading = true;
        _favError = null;
        _favAuthExpired = false;
      });
    }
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
          _favError = null;
          _favAuthExpired = false;
        });
        if (isDefaultFavFirstPage) {
          unawaited(SwrSnapshotStore.instance.writeJson(
            scope,
            SwrSnapshotStore.slotFavoritesDefault,
            SwrSnapshotStore.favoritePageToJson(res),
          ));
        }
      }
    } catch (e) {
      if (mounted && reqId == _favRequestSeq) {
        final expired = isSessionExpiredError(e);
        if (!hydratedFromDisk || expired) {
          final i18n = ref.read(appI18nProvider);
          setState(() {
            _favAuthExpired = expired;
            _favError = expired ? i18n.s.sessionExpiredMessage : '$e'.replaceFirst('Exception: ', '');
          });
        }
      }
    } finally {
      if (mounted && reqId == _favRequestSeq) {
        setState(() => _favLoading = false);
      }
    }
  }

  Future<void> _loadNovelFavorites() async {
    if (!mounted) return;
    final hybrid = ref.read(hybridControllerProvider);
    if (!hybrid.account.isLoggedIn) return;
    final reqId = ++_novelFavRequestSeq;
    setState(() {
      _novelFavLoading = true;
      _novelFavError = null;
      _novelFavAuthExpired = false;
    });
    try {
      final res = await ref
          .read(hybridControllerProvider.notifier)
          .activeSource
          .getNovelFavorites(page: _novelPage, folderId: _novelFolderId, order: _novelOrder);
      if (mounted && reqId == _novelFavRequestSeq) {
        if (_novelPage == 1 && res.novels.isNotEmpty) {
          _novelFavPageSize = res.novels.length;
        }
        setState(() {
          _novelFavs = res.novels;
          _novelFavTotal = res.total;
          if (res.folders.isNotEmpty || _novelFolderId.isEmpty) {
            _novelFolders = res.folders;
          }
          _novelFavLoading = false;
        });
      }
    } catch (e) {
      if (mounted && reqId == _novelFavRequestSeq) {
        final expired = isSessionExpiredError(e);
        final i18n = ref.read(appI18nProvider);
        setState(() {
          _novelFavAuthExpired = expired;
          _novelFavError = expired ? i18n.s.sessionExpiredMessage : '$e'.replaceFirst('Exception: ', '');
          _novelFavLoading = false;
        });
      }
    }
  }

  void _showCloudFavError(Object err) {
    if (!mounted) return;
    final i18n = ref.read(appI18nProvider);
    final expired = isSessionExpiredError(err);
    showCupertinoDialog<void>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(expired ? i18n.s.sessionExpiredTitle : i18n.s.favOpFailed),
        content: Text(expired ? i18n.s.sessionExpiredMessage : '$err'.replaceFirst('Exception: ', '')),
        actions: [
          CupertinoDialogAction(child: Text(expired ? i18n.s.cancel : i18n.s.ok), onPressed: () => Navigator.pop(ctx)),
          if (expired)
            CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: () async {
                Navigator.pop(ctx);
                if (!mounted) return;
                final ok = await showAccountLoginSheet(context, ref);
                if (ok && mounted) {
                  await _reloadCloudFavs(isNovel: ref.read(hybridControllerProvider).favContentType == 'novel');
                }
              },
              child: Text(i18n.s.reloginNow),
            ),
        ],
      ),
    );
  }

  Future<void> _reloadCloudFavs({required bool isNovel}) async {
    if (isNovel) {
      await _loadNovelFavorites();
    } else {
      _favCache.clear();
      await _loadFavorites(forceRefresh: true);
    }
  }

  Future<void> _createCloudFolder({required bool isNovel}) async {
    final i18n = ref.read(appI18nProvider);
    final ctrl = TextEditingController();
    final name = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.novelFolderNew),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: CupertinoTextField(
            controller: ctrl,
            autofocus: true,
            placeholder: i18n.s.enterFolderName,
          ),
        ),
        actions: [
          CupertinoDialogAction(child: Text(i18n.s.cancel), onPressed: () => Navigator.pop(ctx)),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(i18n.s.create),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty) return;
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      if (isNovel) {
        await src.manageNovelFavoriteFolder(type: 'add', folderName: name);
      } else {
        await src.manageFavoriteFolder(type: 'add', folderId: '0', folderName: name);
      }
      await _reloadCloudFavs(isNovel: isNovel);
    } catch (e) {
      _showCloudFavError(e);
    }
  }

  Future<void> _renameCloudFolder({required bool isNovel, required FavoriteFolder folder}) async {
    final i18n = ref.read(appI18nProvider);
    final ctrl = TextEditingController(text: folder.name);
    final name = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.renameFolder),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: CupertinoTextField(
            controller: ctrl,
            autofocus: true,
            placeholder: i18n.s.enterNewName,
          ),
        ),
        actions: [
          CupertinoDialogAction(child: Text(i18n.s.cancel), onPressed: () => Navigator.pop(ctx)),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(i18n.s.save),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty || name == folder.name) return;
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      if (isNovel) {
        await src.manageNovelFavoriteFolder(type: 'edit', folderId: folder.folderId, folderName: name);
      } else {
        await src.manageFavoriteFolder(type: 'edit', folderId: folder.folderId, folderName: name);
      }
      await _reloadCloudFavs(isNovel: isNovel);
    } catch (e) {
      _showCloudFavError(e);
    }
  }

  Future<void> _deleteCloudFolder({required bool isNovel, required FavoriteFolder folder}) async {
    final i18n = ref.read(appI18nProvider);
    final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.deleteFolder),
        content: Text(i18n.td(folder.name)),
        actions: [
          CupertinoDialogAction(child: Text(i18n.s.cancel), onPressed: () => Navigator.pop(ctx, false)),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(i18n.s.delete),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      if (isNovel) {
        await src.manageNovelFavoriteFolder(type: 'del', folderId: folder.folderId);
        if (mounted && _novelFolderId == folder.folderId) {
          setState(() {
            _novelFolderId = '';
            _novelPage = 1;
            _novelFavPageSize = 0;
          });
        }
      } else {
        await src.manageFavoriteFolder(type: 'del', folderId: folder.folderId);
        if (mounted && _folderId == folder.folderId) {
          setState(() {
            _folderId = '0';
            _page = 1;
          });
        }
      }
      await _reloadCloudFavs(isNovel: isNovel);
    } catch (e) {
      _showCloudFavError(e);
    }
  }

  Future<void> _openCloudFolderManageSheet({required bool isNovel, required FavoriteFolder folder}) async {
    final i18n = ref.read(appI18nProvider);
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(i18n.td(folder.name)),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () {
              Navigator.pop(ctx);
              _renameCloudFolder(isNovel: isNovel, folder: folder);
            },
            child: Text(i18n.s.renameFolder),
          ),
          CupertinoActionSheetAction(
            isDestructiveAction: true,
            onPressed: () {
              Navigator.pop(ctx);
              _deleteCloudFolder(isNovel: isNovel, folder: folder);
            },
            child: Text(i18n.s.deleteFolder),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(ctx),
          child: Text(i18n.s.cancel),
        ),
      ),
    );
  }

  Future<void> _openUnifiedCloudFolderManager({required String initialType}) async {
    final i18n = ref.read(appI18nProvider);
    var activeType = initialType;
    var sheetLoading = false;

    if (activeType == 'novel' && _novelFolders.isEmpty) {
      await _loadNovelFavorites();
    } else if (activeType == 'comic' && _folders.isEmpty && _favResult == null) {
      await _loadFavorites();
    }
    if (!mounted) return;

    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final isNovel = activeType == 'novel';
          final list = isNovel
              ? _novelFolders
              : (_folders.isNotEmpty ? _folders : (_favResult?.folders ?? const <FavoriteFolder>[]));

          Future<void> switchType(String next) async {
            activeType = next;
            if (next == 'novel' && _novelFolders.isEmpty) {
              setSheetState(() => sheetLoading = true);
              await _loadNovelFavorites();
              if (ctx.mounted) setSheetState(() => sheetLoading = false);
            } else if (next == 'comic' && _folders.isEmpty && _favResult == null) {
              setSheetState(() => sheetLoading = true);
              await _loadFavorites();
              if (ctx.mounted) setSheetState(() => sheetLoading = false);
            } else {
              setSheetState(() {});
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
                          Text(
                            i18n.s.cloudFolderManagerTitle,
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                          ),
                          CupertinoButton(
                            padding: EdgeInsets.zero,
                            onPressed: () async {
                              await _createCloudFolder(isNovel: isNovel);
                              if (ctx.mounted) setSheetState(() {});
                            },
                            child: Text(i18n.s.newPlus),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      LiquidSlidingRail<String>(
                        value: activeType,
                        items: [
                          (value: 'comic', label: i18n.s.favContentComic),
                          (value: 'novel', label: i18n.s.favContentNovel),
                        ],
                        onChanged: switchType,
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: sheetLoading
                            ? const Center(child: CupertinoActivityIndicator())
                            : list.isEmpty
                                ? Center(
                                    child: Text(
                                      i18n.s.noCustomCloudFolders,
                                      style: TextStyle(fontSize: 13, color: LiquidTokens.muted(ctx)),
                                    ),
                                  )
                                : LiquidSolidCard(
                                    padding: EdgeInsets.zero,
                                    child: ListView.separated(
                                      itemCount: list.length,
                                      separatorBuilder: (_, __) => Container(height: 0.7, color: LiquidTokens.separator(ctx)),
                                      itemBuilder: (_, idx) {
                                        final f = list[idx];
                                        return CupertinoListTile(
                                          title: Text(i18n.td(f.name)),
                                          subtitle: Text(
                                            '#${f.folderId}',
                                            style: TextStyle(fontSize: 11, color: LiquidTokens.muted(ctx)),
                                          ),
                                          trailing: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              CupertinoButton(
                                                padding: const EdgeInsets.all(6),
                                                onPressed: () async {
                                                  await _renameCloudFolder(isNovel: isNovel, folder: f);
                                                  if (ctx.mounted) setSheetState(() {});
                                                },
                                                child: Icon(
                                                  CupertinoIcons.pencil,
                                                  size: 18,
                                                  color: LiquidTokens.accentStrong(ctx),
                                                ),
                                              ),
                                              CupertinoButton(
                                                padding: const EdgeInsets.all(6),
                                                onPressed: () async {
                                                  await _deleteCloudFolder(isNovel: isNovel, folder: f);
                                                  if (ctx.mounted) setSheetState(() {});
                                                },
                                                child: Icon(
                                                  CupertinoIcons.trash,
                                                  size: 18,
                                                  color: CupertinoColors.systemRed.resolveFrom(ctx),
                                                ),
                                              ),
                                            ],
                                          ),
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
  }

  Future<void> _openCloudItemActionSheet({
    required bool isNovel,
    required String itemId,
    required String title,
    required List<FavoriteFolder> folders,
  }) async {
    final i18n = ref.read(appI18nProvider);
    final action = await showCupertinoModalPopup<String>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(i18n.td(title)),
        actions: [
          if (folders.isNotEmpty)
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
          child: Text(i18n.s.cancel),
        ),
      ),
    );
    if (action == null || !mounted) return;
    final src = ref.read(hybridControllerProvider.notifier).activeSource;
    if (action == 'move') {
      final chosen = await showCupertinoModalPopup<String>(
        context: context,
        builder: (ctx) => CupertinoActionSheet(
          title: Text(i18n.s.chooseTargetCloudFolder),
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
      if (chosen == null) return;
      try {
        if (isNovel) {
          await src.manageNovelFavoriteFolder(type: 'move', folderId: chosen, novelId: itemId);
        } else {
          await src.manageFavoriteFolder(type: 'move', folderId: chosen, albumId: itemId);
        }
        await _reloadCloudFavs(isNovel: isNovel);
      } catch (e) {
        _showCloudFavError(e);
      }
      return;
    }
    if (action == 'remove') {
      try {
        if (isNovel) {
          await src.toggleNovelFavorite(itemId);
        } else {
          await src.removeFavorite(itemId);
        }
        await _reloadCloudFavs(isNovel: isNovel);
      } catch (e) {
        _showCloudFavError(e);
      }
    }
  }

  Future<void> _createOfflineFolder() async {
    final i18n = ref.read(appI18nProvider);
    final ctrl = TextEditingController();
    final name = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.newOfflineFolderTitle),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: CupertinoTextField(controller: ctrl, placeholder: i18n.s.enterFolderName),
        ),
        actions: [
          CupertinoDialogAction(child: Text(i18n.s.cancel), onPressed: () => Navigator.pop(ctx)),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(i18n.s.create),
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
    final i18n = ref.read(appI18nProvider);
    final ctrl = TextEditingController(text: folder.name);
    final name = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.renameFolder),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: CupertinoTextField(controller: ctrl, placeholder: i18n.s.enterNewName),
        ),
        actions: [
          CupertinoDialogAction(child: Text(i18n.s.cancel), onPressed: () => Navigator.pop(ctx)),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(i18n.s.save),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty || name == folder.name) return;
    await ref.read(hybridControllerProvider.notifier).renameOfflineFolder(folder.folderId, name);
  }

  Future<void> _deleteOfflineFolder(OfflineFolderModel folder) async {
    final i18n = ref.read(appI18nProvider);
    final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.deleteOfflineFolderTitle),
        content: Text(i18n.fmt(i18n.s.deleteOfflineFolderMsgTpl, {'name': folder.name})),
        actions: [
          CupertinoDialogAction(child: Text(i18n.s.cancel), onPressed: () => Navigator.pop(ctx, false)),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(i18n.s.delete),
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
    final i18n = ref.read(appI18nProvider);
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
            child: Text(i18n.s.renameFolder),
          ),
          CupertinoActionSheetAction(
            isDestructiveAction: true,
            onPressed: () {
              Navigator.pop(ctx);
              _deleteOfflineFolder(folder);
            },
            child: Text(i18n.s.deleteFolder),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(ctx),
          child: Text(i18n.s.cancel),
        ),
      ),
    );
  }

  Future<void> _pickMoveOfflineFolder(String albumId, String currentFolderId) async {
    final i18n = ref.read(appI18nProvider);
    final folders = ref.read(hybridControllerProvider).offlineFolders;
    final chosen = await showCupertinoModalPopup<String>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(i18n.s.moveToFolderTitle),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx, ''),
            child: Text(currentFolderId.isEmpty ? '✓ ${i18n.s.uncategorized}' : i18n.s.uncategorized),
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
          child: Text(i18n.s.cancel),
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
    final i18n = ref.read(appI18nProvider);
    final ctrl = TextEditingController();
    final name = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.newShelfTitle),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: CupertinoTextField(controller: ctrl, placeholder: i18n.s.enterShelfName),
        ),
        actions: [
          CupertinoDialogAction(child: Text(i18n.s.cancel), onPressed: () => Navigator.pop(ctx)),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(i18n.s.create),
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
    final i18n = ref.read(appI18nProvider);
    final ctrl = TextEditingController(text: shelf.name);
    final name = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.renameShelfTitle),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: CupertinoTextField(controller: ctrl, placeholder: i18n.s.enterNewName),
        ),
        actions: [
          CupertinoDialogAction(child: Text(i18n.s.cancel), onPressed: () => Navigator.pop(ctx)),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(i18n.s.save),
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
    final i18n = ref.read(appI18nProvider);
    final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.deleteLocalShelfTitle),
        content: Text(i18n.fmt(i18n.s.deleteLocalShelfMsgTpl, {'name': shelf.name})),
        actions: [
          CupertinoDialogAction(child: Text(i18n.s.cancel), onPressed: () => Navigator.pop(ctx, false)),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(i18n.s.delete),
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
    final i18n = ref.read(appI18nProvider);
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
            child: Text(i18n.s.renameFolder),
          ),
          CupertinoActionSheetAction(
            isDestructiveAction: true,
            onPressed: () {
              Navigator.pop(ctx);
              _deleteShelf(shelf);
            },
            child: Text(i18n.s.deleteFolder),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(ctx),
          child: Text(i18n.s.cancel),
        ),
      ),
    );
  }

  Future<void> _loadLanLibrary({bool scan = false}) async {
    if (!ref.read(hybridControllerProvider).hasLanLibrary) return;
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
    final i18n = ref.read(appI18nProvider);
    final folders = ref.read(hybridControllerProvider).offlineFolders;
    var folderId = '';
    if (folders.isNotEmpty) {
      final chosen = await showCupertinoModalPopup<String>(
        context: context,
        builder: (ctx) => CupertinoActionSheet(
          title: Text(i18n.s.chooseOfflineFolderShort),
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
          title: Text(added > 0 ? i18n.s.highSpeedCacheStarted : i18n.s.alreadyInOfflineQueue),
          content: Text(
            added > 0
                ? i18n.fmt(i18n.s.highSpeedCacheMsgTpl, {'title': i18n.td(item.title), 'count': added})
                : i18n.s.alreadyInQueueMsg,
          ),
          actions: [CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx))],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showCupertinoDialog(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: Text(i18n.s.cacheFailed),
          content: Text('$e'.replaceFirst('Exception: ', '')),
          actions: [CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx))],
        ),
      );
    }
  }

  Future<void> _openLanLocalItem(LocalLibraryItem item) async {
    final i18n = ref.read(appI18nProvider);
    final displayTitle = i18n.td(item.title);
    if (item.format == 'pdf') {
      showCupertinoDialog(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: Text(displayTitle),
          content: Text(i18n.s.localPdfAlertMsg),
          actions: [CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx))],
        ),
      );
      return;
    }
    final lan = ref.read(hybridControllerProvider.notifier).lanSource;
    final eps = await lan.getLocalEpisodes(item.albumId);
    if (!mounted || eps.isEmpty) return;
    final isNumericId = item.fromJmlis;
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(displayTitle),
        message: Text(
          i18n.fmt(i18n.s.lanActionMetaTpl, {
            'chapters': eps.length,
            'mb': (item.sizeBytes / 1024 / 1024).toStringAsFixed(1),
          }),
        ),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () {
              Navigator.pop(ctx);
              _cacheLanItemOffline(item);
            },
            child: Text(i18n.s.cacheToPhoneHighSpeed),
          ),
          if (isNumericId)
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(ctx);
                openAlbumDetailScreen(context, item.albumId);
              },
              child: Text(i18n.s.viewOnlineDetail),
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
                    ? i18n.fmt(i18n.s.readNowSingleTpl, {
                        'label': ep.name.isEmpty
                            ? i18n.fmt(i18n.s.chapterLabelTpl, {'index': ep.index, 'name': ''}).trim()
                            : i18n.td(ep.name),
                      })
                    : (ep.name.isEmpty
                        ? i18n.fmt(i18n.s.readChapterIdxTpl, {'index': ep.index})
                        : i18n.fmt(i18n.s.readChapterNameTpl, {'name': i18n.td(ep.name)})),
              ),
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

  void _syncDownloadPolling(List<ServerDownloadTask> list) {
    final hasActive = list.any((t) => t.status == 'running' || t.status == 'pending');
    if (hasActive && _tab == 'downloads' && ref.read(hybridControllerProvider).isFullLanConnected) {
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

  Future<void> _loadCloudTracked() async {
    if (!mounted) return;
    final account = ref.read(hybridControllerProvider).account;
    if (!account.isLoggedIn) return;
    setState(() => _cloudTrackedLoading = true);
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final res = await src.getCloudTrackingList(page: 1);
      if (mounted) {
        setState(() {
          _cloudTracked = res.items;
          _cloudTrackedTotal = res.total;
        });
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _cloudTrackedLoading = false);
    }
  }

  Future<void> _syncCloudTracked() async {
    if (_syncingCloudTracked) return;
    final i18n = ref.read(appI18nProvider);
    setState(() => _syncingCloudTracked = true);
    try {
      final imported = await ref.read(hybridControllerProvider.notifier).importCloudTrackingToLocal();
      await _loadCloudTracked();
      if (!mounted) return;
      showCupertinoDialog(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: Text(i18n.s.syncCloudTracked),
          content: Text(i18n.fmt(i18n.s.cloudSyncedTpl, {'count': imported})),
          actions: [CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx))],
        ),
      );
    } catch (e) {
      if (mounted) {
        final expired = isSessionExpiredError(e);
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: Text(expired ? i18n.s.sessionExpiredTitle : i18n.s.syncCloudTracked),
            content: Text(expired ? i18n.s.sessionExpiredMessage : '$e'.replaceFirst('Exception: ', '')),
            actions: [
              CupertinoDialogAction(child: Text(expired ? i18n.s.cancel : i18n.s.ok), onPressed: () => Navigator.pop(ctx)),
              if (expired)
                CupertinoDialogAction(
                  isDefaultAction: true,
                  onPressed: () async {
                    Navigator.pop(ctx);
                    if (!mounted) return;
                    final ok = await showAccountLoginSheet(context, ref);
                    if (ok && mounted) {
                      await _loadCloudTracked();
                    }
                  },
                  child: Text(i18n.s.reloginNow),
                ),
            ],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _syncingCloudTracked = false);
    }
  }

  Future<void> _loadDownloads({bool silent = false}) async {
    if (!ref.read(hybridControllerProvider).isFullLanConnected) return;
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

  String _offlineBadgeText(AppI18n i18n, OfflineAlbumGroup g) {
    if (g.hasActiveDownload) {
      final total = g.tasks.where((t) => t.status.isIncomplete).fold<int>(0, (s, t) => s + t.totalPages);
      if (total <= 0) return i18n.s.badgePreparing;
      return i18n.fmt(i18n.s.badgeDownloadingTpl, {'pct': (g.activeProgress * 100).round()});
    }
    if (g.hasFailedTask) return i18n.s.badgeFailed;
    if (g.hasPausedTask) return i18n.s.badgePaused;
    if (g.chapters.length > 1) {
      return i18n.fmt(i18n.s.badgeChaptersPagesTpl, {'chapters': g.chapters.length, 'pages': g.totalPages});
    }
    return '${g.totalPages}P';
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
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
          _novelFolderId = '';
          _novelPage = 1;
          _novelFavPageSize = 0;
          _novelFavError = null;
        });
        if (next.favContentType == 'novel') {
          _loadNovelFavorites();
        } else {
          _loadFavorites(forceRefresh: true);
        }
        if (_tab == 'tracked') {
          _loadCloudTracked();
        }
      } else if (wasLoggedIn && !isLoggedIn) {
        _favCache.clear();
        setState(() {
          _favResult = null;
          _folders = const [];
          _folderId = '0';
          _page = 1;
          _favError = null;
          _favAuthExpired = false;
          _novelFavs = const [];
          _novelFolders = const [];
          _novelFavTotal = 0;
          _novelFolderId = '';
          _novelPage = 1;
          _novelFavPageSize = 0;
          _novelFavError = null;
          _novelFavAuthExpired = false;
          _cloudTracked = const [];
          _cloudTrackedTotal = 0;
        });
      } else if (modeChanged) {
        _favCache.clear();
        if (isLoggedIn) {
          setState(() {
            _folderId = '0';
            _page = 1;
            _novelFolderId = '';
            _novelPage = 1;
            _novelFavPageSize = 0;
          });
          if (next.favContentType == 'novel') {
            _loadNovelFavorites();
          } else {
            _loadFavorites(forceRefresh: true);
          }
          if (_tab == 'tracked') {
            _loadCloudTracked();
          }
        }
        if (_tab == 'shelves') {
          _loadShelves();
        }
      }
      final lanConnChanged = prev != null &&
          prev.connectedServerUrl != next.connectedServerUrl &&
          next.hasLanLibrary;
      if (lanConnChanged && _tab == 'lan_lib') {
        _loadLanLibrary();
      }
    });

    final hasLanLibrary = ref.watch(hybridControllerProvider.select((s) => s.hasLanLibrary));
    final isFullLan = ref.watch(hybridControllerProvider.select((s) => s.isFullLanConnected));
    final account = ref.watch(hybridControllerProvider.select((s) => s.account));
    final history = ref.watch(hybridControllerProvider.select((s) => s.history));
    final bookmarks = ref.watch(hybridControllerProvider.select((s) => s.bookmarks));
    final tracked = ref.watch(hybridControllerProvider.select((s) => s.tracked));
    final trackedUpdates = tracked.where((t) => t.hasUpdate).length;
    final tabOptions = [
      (value: 'fav', label: i18n.s.libTabFav),
      (value: 'shelves', label: i18n.s.libTabShelves),
      (value: 'tracked', label: i18n.s.libTabTracked),
      (value: 'bookmarks', label: i18n.s.libTabBookmarks),
      (value: 'history', label: i18n.s.libTabHistory),
      if (hasLanLibrary) (value: 'lan_lib', label: i18n.s.libTabLanLib),
      if (isFullLan) (value: 'downloads', label: i18n.s.libTabDownloads),
    ];
    final currentTab = tabOptions.any((t) => t.value == _tab) ? _tab : 'fav';

    final desktop = isDesktopLayout(context);
    final rawTabSlivers = currentTab == 'fav'
        ? _buildFavorites(context, account)
        : currentTab == 'shelves'
            ? _buildShelves(context)
            : currentTab == 'tracked'
                ? _buildTracked(context, tracked)
                : currentTab == 'bookmarks'
                    ? _buildBookmarks(context, bookmarks)
                    : currentTab == 'history'
                        ? _buildHistory(context, history)
                        : currentTab == 'lan_lib'
                            ? _buildLanLibrary(context)
                            : _buildDownloads(context);
    final framedTabSlivers = desktop
        ? rawTabSlivers
            .map<Widget>(
              (s) => s is SliverFillRemaining
                  ? s
                  : DesktopSliverContentFrame(horizontalPadding: 12, sliver: s),
            )
            .toList()
        : rawTabSlivers;

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: CustomScrollView(
        physics: desktop
            ? const ClampingScrollPhysics()
            : const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          if (desktop)
            DesktopPageHeader(
              title: i18n.s.libraryTitle,
              center: Align(
                alignment: Alignment.centerLeft,
                child: LiquidEditorialTabBar<String>(
                  value: currentTab,
                  items: tabOptions,
                  dotValues: {if (trackedUpdates > 0) 'tracked'},
                  onChanged: (val) {
                    setState(() => _tab = val);
                    if (val != 'downloads') {
                      _dlPollTimer?.cancel();
                      _dlPollTimer = null;
                    }
                    if (val == 'fav') {
                      if (ref.read(hybridControllerProvider).favContentType == 'novel') {
                        if (_novelFavs.isEmpty && !_novelFavLoading) _loadNovelFavorites();
                      } else if (_favResult == null) {
                        _loadFavorites();
                      }
                    }
                    if (val == 'tracked') _loadCloudTracked();
                    if (val == 'shelves') {
                      _loadShelves();
                      ref.read(hybridControllerProvider.notifier).refreshOfflineState();
                    }
                    if (val == 'lan_lib') _loadLanLibrary();
                    if (val == 'downloads') _loadDownloads();
                  },
                ),
              ),
            )
          else ...[
            CupertinoSliverNavigationBar(
              largeTitle: Text(i18n.s.libraryTitle),
              backgroundColor: LiquidTokens.tintedGlassFill(context),
              border: Border(bottom: BorderSide(color: LiquidTokens.separator(context), width: 0.5)),
            ),
            CupertinoSliverRefreshControl(
              onRefresh: () async {
                if (currentTab == 'fav') {
                  if (ref.read(hybridControllerProvider).favContentType == 'novel') {
                    await _loadNovelFavorites();
                  } else {
                    await _loadFavorites(forceRefresh: true);
                  }
                } else if (currentTab == 'shelves') {
                  await Future.wait([
                    _loadShelves(),
                    ref.read(hybridControllerProvider.notifier).refreshOfflineState(),
                  ]);
                } else if (currentTab == 'tracked') {
                  await _loadCloudTracked();
                } else if (currentTab == 'lan_lib') {
                  await _loadLanLibrary(scan: true);
                } else if (currentTab == 'downloads') {
                  await _loadDownloads();
                }
              },
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                child: LiquidEditorialTabBar<String>(
                  value: currentTab,
                  items: tabOptions,
                  dotValues: {if (trackedUpdates > 0) 'tracked'},
                  onChanged: (val) {
                    setState(() => _tab = val);
                    if (val != 'downloads') {
                      _dlPollTimer?.cancel();
                      _dlPollTimer = null;
                    }
                    if (val == 'fav') {
                      if (ref.read(hybridControllerProvider).favContentType == 'novel') {
                        if (_novelFavs.isEmpty && !_novelFavLoading) _loadNovelFavorites();
                      } else if (_favResult == null) {
                        _loadFavorites();
                      }
                    }
                    if (val == 'tracked') _loadCloudTracked();
                    if (val == 'shelves') {
                      _loadShelves();
                      ref.read(hybridControllerProvider.notifier).refreshOfflineState();
                    }
                    if (val == 'lan_lib') _loadLanLibrary();
                    if (val == 'downloads') _loadDownloads();
                  },
                ),
              ),
            ),
          ],
          if (desktop) const SliverToBoxAdapter(child: SizedBox(height: 16)),
          ...framedTabSlivers,
          SliverToBoxAdapter(child: SizedBox(height: desktop ? 36 : 112)),
        ],
      ),
    );
  }

  List<Widget> _buildFavorites(BuildContext context, UserAccountStatus account) {
    final i18n = ref.watch(appI18nProvider);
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
                    Text(i18n.s.favLoginTitle, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    Text(
                      i18n.s.favLoginDesc,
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
                        child: Text(
                          i18n.s.loginNow,
                          style: const TextStyle(color: CupertinoColors.white, fontWeight: FontWeight.w600),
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

    final favContentType = ref.watch(hybridControllerProvider.select((s) => s.favContentType));
    final folders = _folders.isNotEmpty ? _folders : (_favResult?.folders ?? const <FavoriteFolder>[]);
    final albums = _favResult?.albums ?? const <ComicSummary>[];
    final gridSetting = ref.watch(hybridControllerProvider.select((s) => s.settings.gridColumns));
    final favGridMetrics = resolveComicGridMetrics(resolveComicGridColumns(context, gridSetting));
    final ctrl = ref.read(hybridControllerProvider.notifier);

    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          child: LiquidGlassDock(
            rows: [
              Row(
                children: [
                  Expanded(
                    child: favContentType == 'comic'
                        ? LiquidSoftTagScrollRow(
                            children: [
                              LiquidSoftTag(
                                label: i18n.s.searchTypeAll,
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
                                const SizedBox(width: 4),
                                LiquidSoftTag(
                                  label: i18n.td(f.name),
                                  active: _folderId == f.folderId,
                                  onLongPress: () => _openCloudFolderManageSheet(isNovel: false, folder: f),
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
                          )
                        : LiquidSoftTagScrollRow(
                            children: [
                              LiquidSoftTag(
                                label: i18n.s.novelFolderAll,
                                active: _novelFolderId.isEmpty,
                                compact: true,
                                onTap: () {
                                  setState(() {
                                    _novelFolderId = '';
                                    _novelPage = 1;
                                    _novelFavPageSize = 0;
                                  });
                                  _loadNovelFavorites();
                                },
                              ),
                              for (final f in _novelFolders) ...[
                                const SizedBox(width: 4),
                                LiquidSoftTag(
                                  label: i18n.td(f.name),
                                  active: _novelFolderId == f.folderId,
                                  compact: true,
                                  onLongPress: () => _openCloudFolderManageSheet(isNovel: true, folder: f),
                                  onTap: () {
                                    setState(() {
                                      _novelFolderId = f.folderId;
                                      _novelPage = 1;
                                      _novelFavPageSize = 0;
                                    });
                                    _loadNovelFavorites();
                                  },
                                ),
                              ],
                            ],
                          ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 112,
                    child: LiquidSlidingRail<String>(
                      value: favContentType,
                      items: [
                        (value: 'comic', label: i18n.s.favContentComic),
                        (value: 'novel', label: i18n.s.favContentNovel),
                      ],
                      onChanged: (v) async {
                        await ctrl.setFavContentType(v);
                        if (!mounted) return;
                        if (v == 'novel') {
                          _loadNovelFavorites();
                        } else if (_favResult == null) {
                          _loadFavorites();
                        }
                      },
                    ),
                  ),
                ],
              ),
              Row(
                children: [
                  Expanded(
                    child: favContentType == 'comic'
                        ? LiquidSlidingRail<String>(
                            value: _orderBy,
                            items: [
                              (value: 'mr', label: i18n.s.favOrderTime),
                              (value: 'mp', label: i18n.s.favOrderUpdate),
                            ],
                            onChanged: (v) {
                              setState(() {
                                _orderBy = v;
                                _page = 1;
                              });
                              _loadFavorites();
                            },
                          )
                        : LiquidSlidingRail<String>(
                            value: _novelOrder,
                            items: [
                              (value: 'mr', label: i18n.s.orderLatest),
                              (value: 'mv', label: i18n.s.orderMostViewed),
                              (value: 'tf', label: i18n.s.orderMostLiked),
                            ],
                            onChanged: (v) {
                              setState(() {
                                _novelOrder = v;
                                _novelPage = 1;
                                _novelFavPageSize = 0;
                              });
                              _loadNovelFavorites();
                            },
                          ),
                  ),
                  const SizedBox(width: 8),
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    minimumSize: const Size(32, 30),
                    borderRadius: BorderRadius.circular(999),
                    color: LiquidTokens.elevated(context),
                    onPressed: () => _openUnifiedCloudFolderManager(initialType: favContentType),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          CupertinoIcons.slider_horizontal_3,
                          size: 14,
                          color: LiquidTokens.accentStrong(context),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          i18n.s.manageFolders,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: LiquidTokens.ink(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      if (favContentType == 'comic') ...[
        if (_favLoading)
          const SkeletonGridSliver(count: 6)
        else if (_favError != null)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_favAuthExpired) ...[
                      Icon(
                        CupertinoIcons.person_crop_circle_badge_exclam,
                        size: 40,
                        color: LiquidTokens.accentStrong(context),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        i18n.s.sessionExpiredTitle,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 6),
                    ],
                    Text(
                      _favAuthExpired
                          ? _favError!
                          : i18n.fmt(i18n.s.favLoadFailedTpl, {'msg': _favError}),
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13.5, color: LiquidTokens.muted(context)),
                    ),
                    const SizedBox(height: 14),
                    if (_favAuthExpired) ...[
                      CupertinoButton.filled(
                        onPressed: () async {
                          final ok = await showAccountLoginSheet(context, ref);
                          if (ok && mounted) {
                            await _reloadCloudFavs(isNovel: false);
                          }
                        },
                        child: Text(i18n.s.reloginNow),
                      ),
                      const SizedBox(height: 4),
                      CupertinoButton(
                        onPressed: () => _loadFavorites(forceRefresh: true),
                        child: Text(i18n.s.retry),
                      ),
                    ] else
                      CupertinoButton.filled(
                        onPressed: () => _loadFavorites(forceRefresh: true),
                        child: Text(i18n.s.retry),
                      ),
                  ],
                ),
              ),
            ),
          )
        else if (albums.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: Text(i18n.s.favEmpty)),
          )
        else ...[
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: favGridMetrics.crossAxisCount,
                mainAxisSpacing: favGridMetrics.mainAxisSpacing,
                crossAxisSpacing: favGridMetrics.crossAxisSpacing,
                childAspectRatio: favGridMetrics.childAspectRatio,
              ),
              delegate: SliverChildBuilderDelegate(
                (ctx, idx) {
                  final a = albums[idx];
                  return GestureDetector(
                    onLongPress: () => _openCloudItemActionSheet(
                      isNovel: false,
                      itemId: a.albumId,
                      title: a.title,
                      folders: folders,
                    ),
                    child: ModernComicCard(
                      album: a,
                      onTap: () => openAlbumDetailScreen(context, a.albumId, initialSummary: a),
                    ),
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
      ] else ...[
        if (_novelFavLoading)
          const SkeletonGridSliver(count: 6)
        else if (_novelFavError != null)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_novelFavAuthExpired) ...[
                      Icon(
                        CupertinoIcons.person_crop_circle_badge_exclam,
                        size: 40,
                        color: LiquidTokens.accentStrong(context),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        i18n.s.sessionExpiredTitle,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 6),
                    ],
                    Text(
                      _novelFavAuthExpired
                          ? _novelFavError!
                          : i18n.fmt(i18n.s.favLoadFailedTpl, {'msg': _novelFavError}),
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13.5, color: LiquidTokens.muted(context)),
                    ),
                    const SizedBox(height: 14),
                    if (_novelFavAuthExpired) ...[
                      CupertinoButton.filled(
                        onPressed: () async {
                          final ok = await showAccountLoginSheet(context, ref);
                          if (ok && mounted) {
                            await _reloadCloudFavs(isNovel: true);
                          }
                        },
                        child: Text(i18n.s.reloginNow),
                      ),
                      const SizedBox(height: 4),
                      CupertinoButton(
                        onPressed: _loadNovelFavorites,
                        child: Text(i18n.s.retry),
                      ),
                    ] else
                      CupertinoButton.filled(
                        onPressed: _loadNovelFavorites,
                        child: Text(i18n.s.retry),
                      ),
                  ],
                ),
              ),
            ),
          )
        else ...[
          if (_novelFavs.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: Text(i18n.s.novelEmptyFav)),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: favGridMetrics.crossAxisCount,
                  mainAxisSpacing: favGridMetrics.mainAxisSpacing,
                  crossAxisSpacing: favGridMetrics.crossAxisSpacing,
                  childAspectRatio: favGridMetrics.childAspectRatio,
                ),
                delegate: SliverChildBuilderDelegate(
                  (ctx, idx) {
                    final n = _novelFavs[idx];
                    return GestureDetector(
                      onLongPress: () => _openCloudItemActionSheet(
                        isNovel: true,
                        itemId: n.id,
                        title: n.name,
                        folders: _novelFolders,
                      ),
                      child: LiquidSpringControl(
                        onTap: () => Navigator.of(context, rootNavigator: true).push(
                          CupertinoPageRoute(builder: (_) => NovelDetailScreen(novelId: n.id)),
                        ),
                        child: LiquidSolidCard(
                          borderRadius: 18,
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: ModernCoverImage(
                                  coverUrl: n.coverUrl,
                                  fallbacks: n.coverFallbacks,
                                  headers: n.coverHeaders,
                                  borderRadius: 13,
                                  width: double.infinity,
                                ),
                              ),
                              const SizedBox(height: 7),
                              Text(
                                i18n.td(n.name),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, height: 1.25),
                              ),
                              if (n.author.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  i18n.td(n.author),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11, color: LiquidTokens.muted(ctx)),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                  childCount: _novelFavs.length,
                ),
              ),
            ),
          if (_novelPage > 1 ||
              (_novelFavTotal > 0 && _novelFavPageSize > 0
                  ? (_novelPage - 1) * _novelFavPageSize + _novelFavs.length < _novelFavTotal
                  : _novelFavs.isNotEmpty && _novelFavPageSize > 0 && _novelFavs.length >= _novelFavPageSize))
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    CupertinoButton(
                      onPressed: _novelPage > 1
                          ? () {
                              setState(() => _novelPage--);
                              _loadNovelFavorites();
                            }
                          : null,
                      child: Text(i18n.s.prevPage),
                    ),
                    Text('$_novelPage', style: const TextStyle(fontWeight: FontWeight.w600)),
                    CupertinoButton(
                      onPressed: (_novelFavTotal > 0 && _novelFavPageSize > 0
                              ? (_novelPage - 1) * _novelFavPageSize + _novelFavs.length < _novelFavTotal
                              : _novelFavs.isNotEmpty && _novelFavPageSize > 0 && _novelFavs.length >= _novelFavPageSize)
                          ? () {
                              setState(() => _novelPage++);
                              _loadNovelFavorites();
                            }
                          : null,
                      child: Text(i18n.s.nextPage),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ],
    ];
  }

  Future<void> _confirmClearHistory() async {
    final i18n = ref.read(appI18nProvider);
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.clearAllHistoryTitle),
        content: Text(i18n.s.clearAllHistoryMsg),
        actions: [
          CupertinoDialogAction(
            child: Text(i18n.s.cancel),
            onPressed: () => Navigator.pop(ctx, false),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            child: Text(i18n.s.clear),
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
    final i18n = ref.watch(appI18nProvider);
    if (history.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(child: Text(i18n.s.emptyHistory)),
        ),
      ];
    }

    final ctrl = ref.read(hybridControllerProvider.notifier);
    final offlineAlbums = ref.watch(hybridControllerProvider.select((s) => s.offlineAlbums));
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                i18n.fmt(i18n.s.recentHistoryCountTpl, {'count': history.length}),
                style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
              ),
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                onPressed: _confirmClearHistory,
                child: Text(
                  i18n.s.clearAll,
                  style: const TextStyle(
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
        sliver: isDesktopLayout(context)
            ? SliverLayoutBuilder(
                builder: (ctx, constraints) {
                  final cols = constraints.crossAxisExtent >= 1060
                      ? 3
                      : (constraints.crossAxisExtent >= 560 ? 2 : 1);
                  return SliverGrid(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cols,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                      mainAxisExtent: 108,
                    ),
                    delegate: SliverChildBuilderDelegate(
                  (ctx, idx) {
                    final h = history[idx];
                    final pct = h.totalPages > 0 ? ((h.pageIndex + 1) / h.totalPages).clamp(0.0, 1.0) : 0.0;
                    final nav = resolveHistoryNavigation(
                      h,
                      offlineAlbums: offlineAlbums,
                      lanLibrary: _lanLibrary,
                    );
                    final isNovel = nav.isNovel;
                    final novelId = isNovel ? novelIdFromHistoryId(h.albumId) : '';
                    final fallbackTitle = isNovel
                        ? '${i18n.s.novelLocalBadge} #$novelId'
                        : 'JM${h.albumId}';
                    return LiquidSpringControl(
                      onTap: () {
                        if (isNovel) {
                          Navigator.of(context, rootNavigator: true).push(
                            CupertinoPageRoute(builder: (_) => NovelDetailScreen(novelId: novelId)),
                          );
                        } else if (nav.isPdf) {
                          showCupertinoDialog<void>(
                            context: context,
                            builder: (dCtx) => CupertinoAlertDialog(
                              title: Text(h.title.isEmpty ? fallbackTitle : i18n.td(h.title)),
                              content: Text(i18n.s.localPdfAlertMsg),
                              actions: [
                                CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(dCtx)),
                              ],
                            ),
                          );
                        } else if (nav.openReaderDirectly) {
                          openReaderScreen(
                            context,
                            albumId: h.albumId,
                            photoId: h.photoId,
                            title: h.title,
                            source: nav.readerSource,
                            coverUrl: h.coverUrl,
                            initialPage: h.pageIndex,
                          );
                        } else {
                          openAlbumDetailScreen(context, h.albumId);
                        }
                      },
                      child: LiquidSolidCard(
                        borderRadius: 12,
                        padding: const EdgeInsets.all(10),
                        child: Row(
                          children: [
                            ModernCoverImage(coverUrl: h.coverUrl, width: 60, height: 86, borderRadius: 8),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
                                    h.title.isEmpty ? fallbackTitle : i18n.td(h.title),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, height: 1.25),
                                  ),
                                  const SizedBox(height: 6),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(999),
                                    child: Container(
                                      height: 4,
                                      color: LiquidTokens.elevated(ctx),
                                      alignment: Alignment.centerLeft,
                                      child: FractionallySizedBox(
                                        widthFactor: pct,
                                        child: Container(color: LiquidTokens.accentStrong(ctx)),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  Text(
                                    isNovel
                                        ? i18n.fmt(i18n.s.chapterShortTpl, {'chapter': h.pageIndex + 1})
                                        : i18n.fmt(i18n.s.pageShortTpl, {'page': h.pageIndex + 1}),
                                    style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(ctx)),
                                  ),
                                ],
                              ),
                            ),
                            CupertinoButton(
                              padding: const EdgeInsets.symmetric(horizontal: 6),
                              onPressed: () => ctrl.deleteHistoryItem(h.albumId),
                              child: const Icon(CupertinoIcons.trash, size: 16, color: CupertinoColors.systemRed),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                      childCount: history.length,
                    ),
                  );
                },
              )
            : SliverList(
          delegate: SliverChildBuilderDelegate(
            (ctx, idx) {
              final h = history[idx];
              final pct = h.totalPages > 0 ? ((h.pageIndex + 1) / h.totalPages).clamp(0.0, 1.0) : 0.0;
              final nav = resolveHistoryNavigation(
                h,
                offlineAlbums: offlineAlbums,
                lanLibrary: _lanLibrary,
              );
              final isNovel = nav.isNovel;
              final novelId = isNovel ? novelIdFromHistoryId(h.albumId) : '';
              final fallbackTitle = isNovel
                  ? '${i18n.s.novelLocalBadge} #$novelId'
                  : 'JM${h.albumId}';
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: LiquidSpringControl(
                  onTap: () {
                    if (isNovel) {
                      Navigator.of(context, rootNavigator: true).push(
                        CupertinoPageRoute(builder: (_) => NovelDetailScreen(novelId: novelId)),
                      );
                    } else if (nav.isPdf) {
                      showCupertinoDialog<void>(
                        context: context,
                        builder: (dCtx) => CupertinoAlertDialog(
                          title: Text(h.title.isEmpty ? fallbackTitle : i18n.td(h.title)),
                          content: Text(i18n.s.localPdfAlertMsg),
                          actions: [
                            CupertinoDialogAction(
                              child: Text(i18n.s.ok),
                              onPressed: () => Navigator.pop(dCtx),
                            ),
                          ],
                        ),
                      );
                    } else if (nav.openReaderDirectly) {
                      openReaderScreen(
                        context,
                        albumId: h.albumId,
                        photoId: h.photoId,
                        title: h.title,
                        source: nav.readerSource,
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
                                h.title.isEmpty ? fallbackTitle : i18n.td(h.title),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                isNovel
                                    ? i18n.fmt(i18n.s.historyChapterProgressTpl, {
                                        'chapter': h.pageIndex + 1,
                                        'total': h.totalPages > 0 ? h.totalPages : '?',
                                      })
                                    : i18n.fmt(i18n.s.historyProgressTpl, {
                                        'prefix': (h.source == 'local' || h.source == 'offline') ? i18n.s.historyLocalPrefix : '',
                                        'page': h.pageIndex + 1,
                                        'total': h.totalPages,
                                      }),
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
                        if (nav.showResumeButton) ...[
                          const SizedBox(width: 8),
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              if (isNovel) {
                                Navigator.of(context, rootNavigator: true).push(
                                  CupertinoPageRoute(
                                    builder: (_) => NovelReaderScreen(
                                      novelId: novelId,
                                      chapterId: h.photoId,
                                      novelTitle: h.title,
                                      coverUrl: h.coverUrl,
                                    ),
                                  ),
                                );
                              } else {
                                openReaderScreen(
                                  context,
                                  albumId: h.albumId,
                                  photoId: h.photoId,
                                  title: h.title,
                                  source: nav.readerSource,
                                  coverUrl: h.coverUrl,
                                  initialPage: h.pageIndex,
                                );
                              }
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                              decoration: BoxDecoration(
                                color: LiquidTokens.scene(ctx),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                i18n.s.resume,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: CupertinoColors.white,
                                ),
                              ),
                            ),
                          ),
                        ],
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
      final i18n = ref.read(appI18nProvider);
      showCupertinoDialog(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: Text(i18n.s.updateCheckDone),
          content: Text(
            res.updates > 0
                ? i18n.fmt(i18n.s.updateCheckFoundTpl, {'checked': res.checked, 'updates': res.updates})
                : i18n.fmt(i18n.s.updateCheckNoneTpl, {'checked': res.checked}),
          ),
          actions: [CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx))],
        ),
      );
    } catch (e) {
      if (mounted) {
        final i18n = ref.read(appI18nProvider);
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: Text(i18n.s.checkFailed),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx))],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _checkingTracked = false);
    }
  }

  List<Widget> _buildTracked(BuildContext context, List<TrackedComicRecord> tracked) {
    final i18n = ref.watch(appI18nProvider);
    final ctrl = ref.read(hybridControllerProvider.notifier);
    final isLoggedIn = ref.watch(hybridControllerProvider.select((s) => s.account.isLoggedIn));

    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  i18n.fmt(i18n.s.trackedCountTpl, {'count': tracked.length}),
                  style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
                ),
              ),
              if (isLoggedIn) ...[
                LiquidSpringControl(
                  onTap: _syncingCloudTracked ? null : _syncCloudTracked,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                    decoration: BoxDecoration(
                      color: LiquidTokens.accentSoft(context),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_syncingCloudTracked)
                          CupertinoActivityIndicator(radius: 6.5, color: LiquidTokens.accentStrong(context))
                        else
                          Icon(CupertinoIcons.cloud_download, size: 14, color: LiquidTokens.accentStrong(context)),
                        const SizedBox(width: 5),
                        Text(
                          i18n.s.syncCloudTracked,
                          style: TextStyle(
                            color: LiquidTokens.accentStrong(context),
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              if (tracked.isNotEmpty)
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
                          _checkingTracked ? i18n.s.checking : i18n.s.checkAllUpdates,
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
      if (tracked.isEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
            child: Text(
              i18n.s.emptyTrackedHint,
              textAlign: TextAlign.center,
              style: TextStyle(color: LiquidTokens.muted(context), fontSize: 13.5, height: 1.5),
            ),
          ),
        )
      else
        SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: isDesktopLayout(context)
            ? SliverLayoutBuilder(
                builder: (ctx, constraints) {
                  final cols = constraints.crossAxisExtent >= 1060
                      ? 3
                      : (constraints.crossAxisExtent >= 560 ? 2 : 1);
                  return SliverGrid.builder(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cols,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                      mainAxisExtent: 92,
                    ),
                    itemCount: tracked.length,
                itemBuilder: (ctx, idx) {
                  final t = tracked[idx];
                  return LiquidSpringControl(
                    onTap: () => openAlbumDetailScreen(context, t.albumId),
                    child: LiquidSolidCard(
                      borderRadius: 12,
                      padding: const EdgeInsets.all(10),
                      child: Row(
                        children: [
                          ModernCoverImage(coverUrl: t.coverUrl, width: 50, height: 70, borderRadius: 8),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        t.title.isEmpty ? 'JM${t.albumId}' : i18n.td(t.title),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                                      ),
                                    ),
                                    if (t.hasUpdate)
                                      Container(
                                        margin: const EdgeInsets.only(left: 6),
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: CupertinoColors.systemRed,
                                          borderRadius: BorderRadius.circular(5),
                                        ),
                                        child: const Text(
                                          'NEW',
                                          style: TextStyle(color: CupertinoColors.white, fontSize: 9.5, fontWeight: FontWeight.w700),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  i18n.fmt(i18n.s.trackedChapterCountTpl, {'id': t.albumId, 'count': t.knownChapterCount}),
                                  style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(ctx)),
                                ),
                              ],
                            ),
                          ),
                          if (t.hasUpdate)
                            CupertinoButton(
                              padding: const EdgeInsets.symmetric(horizontal: 4),
                              onPressed: () => ctrl.ackTrackedUpdate(
                                t.albumId,
                                knownChapterCount: t.remoteChapterCount > 0 ? t.remoteChapterCount : null,
                                latestPhotoId: t.latestPhotoId,
                              ),
                              child: Icon(CupertinoIcons.checkmark_circle, size: 19, color: LiquidTokens.accentStrong(ctx)),
                            ),
                          CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            onPressed: () => ctrl.untrackComic(t.albumId),
                            child: const Icon(CupertinoIcons.trash, size: 17, color: CupertinoColors.systemRed),
                          ),
                        ],
                      ),
                    ),
                  );
                },
                  );
                },
              )
            : SliverList.builder(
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
                                    t.title.isEmpty ? 'JM${t.albumId}' : i18n.td(t.title),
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
                              i18n.fmt(i18n.s.trackedChapterCountTpl, {'id': t.albumId, 'count': t.knownChapterCount}),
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
      if (isLoggedIn) ...[
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
            child: Text(
              i18n.fmt(
                i18n.s.cloudTrackedTitleTpl,
                {'count': _cloudTrackedTotal > 0 ? _cloudTrackedTotal : _cloudTracked.length},
              ),
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: LiquidTokens.muted(context),
              ),
            ),
          ),
        ),
        if (_cloudTrackedLoading)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: CupertinoActivityIndicator()),
            ),
          )
        else if (_cloudTracked.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                i18n.s.cloudTrackedEmpty,
                style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: isDesktopLayout(context)
                ? SliverLayoutBuilder(
                    builder: (ctx, constraints) {
                      final cols = constraints.crossAxisExtent >= 1060
                          ? 3
                          : (constraints.crossAxisExtent >= 560 ? 2 : 1);
                      return SliverGrid.builder(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: cols,
                          mainAxisSpacing: 10,
                          crossAxisSpacing: 12,
                          mainAxisExtent: 86,
                        ),
                        itemCount: _cloudTracked.length,
                    itemBuilder: (ctx, idx) {
                      final item = _cloudTracked[idx];
                      return LiquidSpringControl(
                        onTap: () => openAlbumDetailScreen(context, item.albumId),
                        child: LiquidSolidCard(
                          borderRadius: 12,
                          padding: const EdgeInsets.all(10),
                          child: Row(
                            children: [
                              ModernCoverImage(
                                coverUrl: item.coverUrl,
                                fallbacks: item.coverFallbacks,
                                headers: item.coverHeaders,
                                width: 46,
                                height: 64,
                                borderRadius: 7,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      item.title.isEmpty ? 'JM${item.albumId}' : i18n.td(item.title),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      'JM${item.albumId}${item.updateAt.isNotEmpty ? ' · ${item.updateAt}' : ''}',
                                      style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(ctx)),
                                    ),
                                  ],
                                ),
                              ),
                              CupertinoButton(
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                onPressed: _togglingCloudTrackedIds.contains(item.albumId)
                                    ? null
                                    : () async {
                                        setState(() => _togglingCloudTrackedIds.add(item.albumId));
                                        try {
                                          await ctrl.activeSource.toggleCloudTracking(item.albumId);
                                          if (mounted) await _loadCloudTracked();
                                        } catch (e) {
                                          _showCloudFavError(e);
                                        } finally {
                                          if (mounted) setState(() => _togglingCloudTrackedIds.remove(item.albumId));
                                        }
                                      },
                                child: _togglingCloudTrackedIds.contains(item.albumId)
                                    ? const CupertinoActivityIndicator(radius: 8)
                                    : const Icon(CupertinoIcons.trash, size: 16, color: CupertinoColors.systemRed),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                      );
                    },
                  )
                : SliverList.builder(
              itemCount: _cloudTracked.length,
              itemBuilder: (ctx, idx) {
                final item = _cloudTracked[idx];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: LiquidSpringControl(
                    onTap: () => openAlbumDetailScreen(context, item.albumId),
                    child: LiquidSolidCard(
                      borderRadius: 18,
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          ModernCoverImage(
                            coverUrl: item.coverUrl,
                            fallbacks: item.coverFallbacks,
                            headers: item.coverHeaders,
                            width: 44,
                            height: 58,
                            borderRadius: 9,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.title.isEmpty ? 'JM${item.albumId}' : i18n.td(item.title),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'JM${item.albumId}${item.updateAt.isNotEmpty ? ' · ${item.updateAt}' : ''}',
                                  style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(ctx)),
                                ),
                              ],
                            ),
                          ),
                          CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            onPressed: _togglingCloudTrackedIds.contains(item.albumId)
                                ? null
                                : () async {
                                    setState(() => _togglingCloudTrackedIds.add(item.albumId));
                                    try {
                                      await ctrl.activeSource.toggleCloudTracking(item.albumId);
                                      if (mounted) {
                                        await _loadCloudTracked();
                                      }
                                    } catch (e) {
                                      _showCloudFavError(e);
                                    } finally {
                                      if (mounted) {
                                        setState(() => _togglingCloudTrackedIds.remove(item.albumId));
                                      }
                                    }
                                  },
                            child: _togglingCloudTrackedIds.contains(item.albumId)
                                ? const CupertinoActivityIndicator(radius: 8)
                                : const Icon(CupertinoIcons.trash, size: 17, color: CupertinoColors.systemRed),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    ];
  }

  Future<void> _editBookmarkNote(BookmarkRecord b) async {
    final i18n = ref.read(appI18nProvider);
    final ctrl = TextEditingController(text: b.note);
    final nextNote = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.editBookmarkNoteTitle),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: CupertinoTextField(
            controller: ctrl,
            placeholder: i18n.s.bookmarkNotePlaceholder,
            autofocus: true,
          ),
        ),
        actions: [
          CupertinoDialogAction(child: Text(i18n.s.cancel), onPressed: () => Navigator.pop(ctx)),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(i18n.s.save),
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
    final i18n = ref.watch(appI18nProvider);
    if (bookmarks.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Text(
              i18n.s.emptyBookmarksHint,
              style: TextStyle(color: LiquidTokens.muted(context), fontSize: 13.5),
            ),
          ),
        ),
      ];
    }
    return [
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: isDesktopLayout(context)
            ? SliverLayoutBuilder(
                builder: (ctx, constraints) {
                  final cols = constraints.crossAxisExtent >= 1060
                      ? 3
                      : (constraints.crossAxisExtent >= 560 ? 2 : 1);
                  return SliverGrid.builder(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cols,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                      mainAxisExtent: 98,
                    ),
                    itemCount: bookmarks.length,
                itemBuilder: (ctx, idx) {
                  final b = bookmarks[idx];
                  return LiquidSpringControl(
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
                      borderRadius: 12,
                      padding: const EdgeInsets.all(10),
                      child: Row(
                        children: [
                          ModernCoverImage(coverUrl: b.coverUrl, width: 52, height: 74, borderRadius: 8),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  b.title.isEmpty ? 'JM${b.albumId}' : i18n.td(b.title),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  i18n.fmt(i18n.s.bookmarkPageTpl, {
                                    'chapter': b.chapterTitle.isNotEmpty ? '${i18n.td(b.chapterTitle)} · ' : '',
                                    'page': b.pageIndex + 1,
                                  }),
                                  style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(ctx)),
                                ),
                                if (b.note.isNotEmpty) ...[
                                  const SizedBox(height: 3),
                                  Text(
                                    i18n.fmt(i18n.s.notePrefixTpl, {'note': b.note}),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 11.5, color: LiquidTokens.ink(ctx)),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            onPressed: () => _editBookmarkNote(b),
                            child: Icon(CupertinoIcons.pencil, size: 16, color: LiquidTokens.accentStrong(ctx)),
                          ),
                          CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            onPressed: () => ref.read(hybridControllerProvider.notifier).toggleBookmark(
                                  albumId: b.albumId,
                                  photoId: b.photoId,
                                  source: b.source,
                                  title: b.title,
                                  chapterTitle: b.chapterTitle,
                                  coverUrl: b.coverUrl,
                                  pageIndex: b.pageIndex,
                                ),
                            child: const Icon(CupertinoIcons.trash, size: 16, color: CupertinoColors.systemRed),
                          ),
                        ],
                      ),
                    ),
                  );
                },
                  );
                },
              )
            : SliverList.builder(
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
                              b.title.isEmpty ? 'JM${b.albumId}' : i18n.td(b.title),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              i18n.fmt(i18n.s.bookmarkPageTpl, {
                                'chapter': b.chapterTitle.isNotEmpty ? '${i18n.td(b.chapterTitle)} · ' : '',
                                'page': b.pageIndex + 1,
                              }),
                              style: TextStyle(fontSize: 12, color: LiquidTokens.muted(ctx)),
                            ),
                            if (b.note.isNotEmpty) ...[
                              const SizedBox(height: 3),
                              Text(
                                i18n.fmt(i18n.s.notePrefixTpl, {'note': b.note}),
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
            title: Text(ref.read(appI18nProvider).s.filePickerError),
            content: Text('$e'),
            actions: [
              CupertinoDialogAction(child: Text(ref.read(appI18nProvider).s.ok), onPressed: () => Navigator.pop(ctx)),
            ],
          ),
        );
      }
      return;
    }

    if (picked == null || picked.files.isEmpty || !mounted) return;

    final i18n = ref.read(appI18nProvider);
    final selectedFiles = picked.files;
    final targetFolderId = (_offlineFolderId != 'all' && _offlineFolderId.isNotEmpty) ? _offlineFolderId : '';
    final statusText = ValueNotifier<String>(i18n.fmt(i18n.s.preparingImportTpl, {'count': selectedFiles.length}));
    var dialogOpen = true;

    showCupertinoDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dctx) => CupertinoAlertDialog(
        title: Text(i18n.s.importingLocalComics),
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
          failures.add(i18n.fmt(i18n.s.unsupportedArchiveErrTpl, {'name': pf.name}));
          continue;
        }
        if (rawPath.isEmpty) {
          failures.add(i18n.fmt(i18n.s.cannotGetLocalPathErr, {'name': pf.name}));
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
      if (imported.isNotEmpty)
        i18n.fmt(i18n.s.importSummarySuccessTpl, {
          'count': imported.length,
          'chapters': totalChapters,
          'pages': totalPages,
        }),
      if (failures.isNotEmpty) ...['', i18n.fmt(i18n.s.importSummaryFailedTpl, {'count': failures.length}), ...failures],
    ];
    await showCupertinoDialog<void>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(failures.isEmpty ? i18n.s.importDone : (imported.isEmpty ? i18n.s.importFailed : i18n.s.importPartial)),
        content: Text(lines.join('\n')),
        actions: [CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx))],
      ),
    );
  }

  Future<void> _revealSavedFile(String savedPath) async {
    try {
      if (isWindowsPlatform) {
        await Process.run('explorer', ['/select,', savedPath]);
        return;
      }
      final parent = File(savedPath).parent;
      await launchUrl(Uri.directory(parent.path), mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  Future<void> _openExportOfflineSheet(OfflineAlbumGroup group) async {
    final i18n = ref.read(appI18nProvider);
    final choice = await showCupertinoModalPopup<({String format, String mode})>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(i18n.fmt(i18n.s.exportTitleTpl, {'title': i18n.td(group.title)})),
        message: Text(i18n.s.exportDesc),
        actions: [
          if (!isDesktopPlatform) ...[
            CupertinoActionSheetAction(
              onPressed: () => Navigator.pop(ctx, (format: 'cbz', mode: 'share')),
              child: Text(i18n.s.shareCbz),
            ),
            CupertinoActionSheetAction(
              onPressed: () => Navigator.pop(ctx, (format: 'zip', mode: 'share')),
              child: Text(i18n.s.shareZip),
            ),
          ],
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx, (format: 'cbz', mode: 'save')),
            child: Text(i18n.s.saveCbz),
          ),
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx, (format: 'zip', mode: 'save')),
            child: Text(i18n.s.saveZip),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          isDefaultAction: true,
          onPressed: () => Navigator.pop(ctx),
          child: Text(i18n.s.cancel),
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
    final i18n = ref.read(appI18nProvider);
    var dialogOpen = true;
    showCupertinoDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dctx) => CupertinoAlertDialog(
        title: Text(i18n.s.packingArchive),
        content: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CupertinoActivityIndicator(radius: 12),
              const SizedBox(height: 10),
              Text(
                '${i18n.td(group.title)} (${i18n.fmt(i18n.s.pagesUnitTpl, {'count': group.totalPages})})',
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
          dialogTitle: i18n.s.saveArchiveDialogTitle,
          fileName: exported.fileName,
          bytes: bytes,
        );
        if (savedPath != null && mounted) {
          await showCupertinoDialog<void>(
            context: context,
            builder: (ctx) => CupertinoAlertDialog(
              title: Text(i18n.s.exportSuccess),
              content: Text(i18n.fmt(i18n.s.exportSavedTpl, {'file': exported.fileName})),
              actions: [
                if (isDesktopPlatform && savedPath.isNotEmpty)
                  CupertinoDialogAction(
                    onPressed: () async {
                      Navigator.pop(ctx);
                      await _revealSavedFile(savedPath);
                    },
                    child: Text(i18n.s.desktopOpenFolder),
                  ),
                CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx)),
              ],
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
            title: Text(i18n.s.exportFailed),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx))],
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
          final i18n = sheetRef.watch(appI18nProvider);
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

          String folderName = i18n.s.uncategorized;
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

          final isJmOnlineAlbum = g.isJmSource;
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
                                  i18n.td(g.title),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  [
                                    if (g.author.isNotEmpty) i18n.td(g.author),
                                    i18n.fmt(i18n.s.offlineChaptersPagesTpl, {
                                      'chapters': g.chapters.length,
                                      'pages': g.totalPages,
                                    }),
                                    i18n.fmt(i18n.s.folderLabelTpl, {'name': folderName}),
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
                                          i18n.s.moveFolder,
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
                                            i18n.s.exportArchive,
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
                                            i18n.s.onlineDetail,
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
                                  ? i18n.fmt(i18n.s.continueOfflinePageTpl, {'page': historyMatch.pageIndex + 1})
                                  : i18n.s.startOfflineReading,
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
                                i18n.fmt(i18n.s.dlTasksCountTpl, {'count': g.tasks.length}),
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
                              i18n.fmt(i18n.s.cachedChaptersCountTpl, {'count': g.chapters.length}),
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
                                    i18n.s.chaptersDownloadingHint,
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
                                          i18n.td(g.chapters[i].chapterTitle),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        subtitle: Text(
                                          i18n.fmt(i18n.s.chapterPagesTapHintTpl, {'pages': g.chapters[i].pageCount}),
                                        ),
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
                              title: Text(i18n.s.deleteWholeOfflineTitle),
                              content: Text(i18n.fmt(i18n.s.deleteWholeOfflineMsgTpl, {'title': i18n.td(g.title)})),
                              actions: [
                                CupertinoDialogAction(
                                  child: Text(i18n.s.cancel),
                                  onPressed: () => Navigator.pop(dctx, false),
                                ),
                                CupertinoDialogAction(
                                  isDestructiveAction: true,
                                  onPressed: () => Navigator.pop(dctx, true),
                                  child: Text(i18n.s.delete),
                                ),
                              ],
                            ),
                          );
                          if (ok == true) {
                            await ctrl.deleteOfflineAlbum(g.albumId);
                          }
                        },
                        child: Text(
                          i18n.s.deleteWholeOfflineBtn,
                          style: const TextStyle(color: CupertinoColors.systemRed, fontWeight: FontWeight.w600),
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
    final i18n = ref.watch(appI18nProvider);
    final offlineAlbums = ref.watch(hybridControllerProvider.select((s) => s.offlineAlbums));
    final offlineFolders = ref.watch(hybridControllerProvider.select((s) => s.offlineFolders));
    final offlineTasks = ref.watch(hybridControllerProvider.select((s) => s.offlineTasks));
    final offlineReady = ref.watch(hybridControllerProvider.select((s) => s.offlineReady));

    final activeDownloadsCount = offlineTasks.where((t) => t.status.isActive).length;
    final downloadedLabel = activeDownloadsCount > 0
        ? i18n.fmt(i18n.s.downloadedBadgeQueueTpl, {'count': offlineAlbums.length, 'active': activeDownloadsCount})
        : i18n.fmt(i18n.s.downloadedBadgeTpl, {'count': offlineAlbums.length});

    final subTabItems = [
      (value: 'items', label: i18n.s.shelfItemsTab),
      (value: 'downloaded', label: downloadedLabel),
    ];

    if (_shelfSubTab == 'downloaded') {
      return _buildOfflineDownloaded(
        context,
        subTabItems: subTabItems,
        offlineAlbums: offlineAlbums,
        offlineFolders: offlineFolders,
        offlineTasks: offlineTasks,
        offlineReady: offlineReady,
      );
    }

    if (_shelvesLoading) {
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: LiquidGlassDock(
              rows: [
                LiquidSlidingRail<String>(
                  value: _shelfSubTab,
                  items: subTabItems,
                  onChanged: (v) => setState(() => _shelfSubTab = v),
                ),
              ],
            ),
          ),
        ),
        const SliverFillRemaining(child: Center(child: CupertinoActivityIndicator())),
      ];
    }
    final gridSetting = ref.watch(hybridControllerProvider.select((s) => s.settings.gridColumns));
    final shelfGridMetrics = resolveComicGridMetrics(resolveComicGridColumns(context, gridSetting));
    final isCompactShelf = shelfGridMetrics.crossAxisCount >= 3;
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
    final filteredShelfItems = _shelfTypeFilter == 'all'
        ? _shelfItems
        : _shelfTypeFilter == 'novel'
            ? _shelfItems.where((it) => it.albumId.startsWith('novel:')).toList()
            : _shelfItems.where((it) => !it.albumId.startsWith('novel:')).toList();

    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LiquidGlassDock(
                rows: [
                  Row(
                    children: [
                      Expanded(
                        child: LiquidSlidingRail<String>(
                          value: _shelfSubTab,
                          items: subTabItems,
                          onChanged: (v) => setState(() => _shelfSubTab = v),
                        ),
                      ),
                      if (activeShelf != null)
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          minimumSize: const Size(30, 30),
                          onPressed: () => _openShelfManageSheet(activeShelf!),
                          child: Icon(CupertinoIcons.ellipsis_circle, size: 19, color: LiquidTokens.accentStrong(context)),
                        ),
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: const Size(30, 30),
                        onPressed: _createShelf,
                        child: Text(
                          i18n.s.newPlus,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: LiquidTokens.accentStrong(context),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_shelves.isNotEmpty)
                    LiquidSoftTagScrollRow(
                      children: [
                        for (int i = 0; i < _shelves.length; i++) ...[
                          if (i > 0) const SizedBox(width: 4),
                          LiquidSoftTag(
                            label: '${_shelves[i].name} (${_shelves[i].itemCount})',
                            active: _shelves[i].shelfId == _selectedShelfId,
                            onLongPress: () => _openShelfManageSheet(_shelves[i]),
                            onTap: () async {
                              final targetId = _shelves[i].shelfId;
                              setState(() => _selectedShelfId = targetId);
                              final items = await ref
                                  .read(hybridControllerProvider.notifier)
                                  .listShelfItems(targetId);
                              if (mounted) setState(() => _shelfItems = items);
                            },
                          ),
                        ],
                      ],
                    ),
                  if (_shelfItems.isNotEmpty)
                    LiquidSlidingRail<String>(
                      value: _shelfTypeFilter,
                      items: [
                        (value: 'all', label: i18n.s.shelfTypeAll),
                        (value: 'comic', label: i18n.s.favContentComic),
                        (value: 'novel', label: i18n.s.favContentNovel),
                      ],
                      onChanged: (v) => setState(() => _shelfTypeFilter = v),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  i18n.s.shelfItemsDesc,
                  style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(context)),
                ),
              ),
            ],
          ),
        ),
      ),
      if (_shelves.isEmpty)
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Text(i18n.s.noShelvesRightTopHint, style: TextStyle(color: LiquidTokens.muted(context))),
          ),
        )
      else if (filteredShelfItems.isEmpty)
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Text(i18n.s.emptyShelfHint, style: TextStyle(color: LiquidTokens.muted(context))),
          ),
        )
      else
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: shelfGridMetrics.crossAxisCount,
              mainAxisSpacing: shelfGridMetrics.mainAxisSpacing,
              crossAxisSpacing: shelfGridMetrics.crossAxisSpacing,
              childAspectRatio: shelfGridMetrics.childAspectRatio,
            ),
            delegate: SliverChildBuilderDelegate(
              (ctx, idx) {
                final it = filteredShelfItems[idx];
                final isNovel = it.albumId.startsWith('novel:');
                final novelId = isNovel ? it.albumId.substring('novel:'.length) : '';
                final isDownloaded = !isNovel && downloadedIds.contains(it.albumId);
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    if (isNovel)
                      LiquidSpringControl(
                        onTap: () => Navigator.of(context, rootNavigator: true).push(
                          CupertinoPageRoute(builder: (_) => NovelDetailScreen(novelId: novelId)),
                        ),
                        child: LiquidSolidCard(
                          borderRadius: 18,
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    ModernCoverImage(
                                      coverUrl: it.coverUrl,
                                      borderRadius: 13,
                                      width: double.infinity,
                                    ),
                                    Positioned(
                                      top: 6,
                                      right: 6,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: CupertinoColors.black.withValues(alpha: 0.58),
                                          borderRadius: BorderRadius.circular(999),
                                        ),
                                        child: Text(
                                          i18n.s.novelLocalBadge,
                                          style: const TextStyle(
                                            color: CupertinoColors.white,
                                            fontSize: 10,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 7),
                              Text(
                                i18n.td(it.title),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, height: 1.25),
                              ),
                              if (it.author.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  i18n.td(it.author),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11, color: LiquidTokens.muted(ctx)),
                                ),
                              ],
                            ],
                          ),
                        ),
                      )
                    else
                      ModernComicCard(
                        badge: isDownloaded ? i18n.s.downloadedChip : null,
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
                      top: isCompactShelf ? 5 : 8,
                      left: isCompactShelf ? 5 : 8,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () async {
                          await ref
                              .read(hybridControllerProvider.notifier)
                              .removeShelfItem(_selectedShelfId, it.albumId);
                          _loadShelves();
                        },
                        child: Container(
                          width: isCompactShelf ? 22 : 26,
                          height: isCompactShelf ? 22 : 26,
                          decoration: BoxDecoration(
                            color: CupertinoColors.black.withValues(alpha: 0.56),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            CupertinoIcons.xmark,
                            size: isCompactShelf ? 11 : 13,
                            color: CupertinoColors.white,
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
              childCount: filteredShelfItems.length,
            ),
          ),
        ),
    ];
  }

  List<Widget> _buildOfflineDownloaded(
    BuildContext context, {
    required List<({String value, String label})> subTabItems,
    required List<OfflineAlbumGroup> offlineAlbums,
    required List<OfflineFolderModel> offlineFolders,
    required List<OfflineDownloadTask> offlineTasks,
    required bool offlineReady,
  }) {
    if (!offlineReady) {
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: LiquidGlassDock(
              rows: [
                LiquidSlidingRail<String>(
                  value: _shelfSubTab,
                  items: subTabItems,
                  onChanged: (v) => setState(() => _shelfSubTab = v),
                ),
              ],
            ),
          ),
        ),
        const SliverFillRemaining(child: Center(child: CupertinoActivityIndicator())),
      ];
    }

    final i18n = ref.watch(appI18nProvider);
    final ctrl = ref.read(hybridControllerProvider.notifier);
    final gridSetting = ref.watch(hybridControllerProvider.select((s) => s.settings.gridColumns));
    final offlineGridMetrics = resolveComicGridMetrics(resolveComicGridColumns(context, gridSetting));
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
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LiquidGlassDock(
                rows: [
                  Row(
                    children: [
                      Expanded(
                        child: LiquidSlidingRail<String>(
                          value: _shelfSubTab,
                          items: subTabItems,
                          onChanged: (v) => setState(() => _shelfSubTab = v),
                        ),
                      ),
                      if (activeFolder != null)
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          minimumSize: const Size(30, 30),
                          onPressed: () => _openOfflineFolderManageSheet(activeFolder!),
                          child: Icon(CupertinoIcons.ellipsis_circle, size: 19, color: LiquidTokens.accentStrong(context)),
                        ),
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: const Size(30, 30),
                        onPressed: _createOfflineFolder,
                        child: Text(
                          i18n.s.newPlus,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: LiquidTokens.accentStrong(context),
                          ),
                        ),
                      ),
                    ],
                  ),
                  LiquidSoftTagScrollRow(
                    children: [
                      LiquidSoftTag(
                        label: i18n.fmt(i18n.s.allCountTpl, {'count': offlineAlbums.length}),
                        active: validFolderId == 'all',
                        onTap: () => setState(() => _offlineFolderId = 'all'),
                      ),
                      const SizedBox(width: 4),
                      LiquidSoftTag(
                        label: i18n.fmt(i18n.s.uncategorizedCountTpl, {'count': uncategorizedCount}),
                        active: validFolderId.isEmpty,
                        onTap: () => setState(() => _offlineFolderId = ''),
                      ),
                      for (final f in offlineFolders) ...[
                        const SizedBox(width: 4),
                        LiquidSoftTag(
                          label: '${f.name} (${offlineAlbums.where((g) => g.folderId == f.folderId).length})',
                          active: validFolderId == f.folderId,
                          onLongPress: () => _openOfflineFolderManageSheet(f),
                          onTap: () => setState(() => _offlineFolderId = f.folderId),
                        ),
                      ],
                    ],
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: LiquidSlidingRail<String>(
                          value: _offlineOrderBy,
                          items: [
                            (value: 'recent', label: i18n.s.orderRecentCached),
                            (value: 'title', label: i18n.s.orderByTitle),
                          ],
                          onChanged: (v) => setState(() => _offlineOrderBy = v),
                        ),
                      ),
                      const SizedBox(width: 8),
                      LiquidSpringControl(
                        onTap: _importOfflineArchives,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                          decoration: BoxDecoration(
                            color: LiquidTokens.accentSoft(context),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: LiquidTokens.accentStrong(context).withValues(alpha: 0.24),
                              width: 0.7,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                CupertinoIcons.tray_arrow_down,
                                size: 13.5,
                                color: LiquidTokens.accentStrong(context),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                i18n.s.importZipCbz,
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
                ],
              ),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  i18n.s.shelfDownloadedDesc,
                  style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(context)),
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
                        i18n.fmt(i18n.s.dlQueueHeaderTpl, {'count': incompleteTasks.length}),
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                      ),
                      if (hasFinishedTasks)
                        CupertinoButton(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(24, 24),
                          onPressed: ctrl.clearFinishedOfflineTasks,
                          child: Text(i18n.s.clearFinished, style: const TextStyle(fontSize: 12)),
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
                    ? i18n.s.emptyDownloadedAllHint
                    : i18n.s.emptyDownloadedFolderHint,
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
              crossAxisCount: offlineGridMetrics.crossAxisCount,
              mainAxisSpacing: offlineGridMetrics.mainAxisSpacing,
              crossAxisSpacing: offlineGridMetrics.crossAxisSpacing,
              childAspectRatio: offlineGridMetrics.childAspectRatio,
            ),
            delegate: SliverChildBuilderDelegate(
              (ctx, idx) {
                final g = visibleAlbums[idx];
                return GestureDetector(
                  onLongPress: () => _pickMoveOfflineFolder(g.albumId, g.folderId),
                  child: ModernComicCard(
                    localCoverPath: g.localCoverPath,
                    badge: _offlineBadgeText(i18n, g),
                    album: ComicSummary(
                      albumId: g.albumId,
                      title: g.title,
                      author: g.author.isNotEmpty
                          ? g.author
                          : i18n.fmt(i18n.s.totalChaptersTpl, {'count': g.chapters.length}),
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
    final i18n = ref.watch(appI18nProvider);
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
                Text(i18n.s.lanLibEmpty, style: TextStyle(color: LiquidTokens.muted(context))),
                const SizedBox(height: 12),
                CupertinoButton.filled(
                  onPressed: () => _loadLanLibrary(scan: true),
                  child: Text(i18n.s.scanServerDir),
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

    final gridSetting = ref.watch(hybridControllerProvider.select((s) => s.settings.gridColumns));
    final lanGridMetrics = resolveComicGridMetrics(resolveComicGridColumns(context, gridSetting));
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
                      placeholder: i18n.s.lanSearchHint,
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
              LiquidGlassDock(
                rows: [
                  LiquidSlidingRail<String>(
                    value: _lanFormat,
                    items: [
                      (value: 'all', label: i18n.s.formatAll),
                      (value: 'folder', label: i18n.s.formatFolder),
                      const (value: 'zip', label: 'ZIP/CBZ'),
                    ],
                    onChanged: (v) => setState(() => _lanFormat = v),
                  ),
                  LiquidSoftTagScrollRow(
                    children: [
                      for (final s in [
                        (id: 'default', label: i18n.s.sortLatestScan),
                        (id: 'size', label: i18n.s.sortBySize),
                        (id: 'pages', label: i18n.s.sortByPages),
                        (id: 'title', label: i18n.s.sortByTitle),
                      ]) ...[
                        LiquidSoftTag(
                          label: s.label,
                          active: _lanSort == s.id,
                          compact: true,
                          onTap: () => setState(() => _lanSort = s.id),
                        ),
                        const SizedBox(width: 4),
                      ],
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      if (filtered.isEmpty)
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Text(i18n.s.lanLibNoMatch, style: TextStyle(color: LiquidTokens.muted(context))),
          ),
        )
      else
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: lanGridMetrics.crossAxisCount,
              mainAxisSpacing: lanGridMetrics.mainAxisSpacing,
              crossAxisSpacing: lanGridMetrics.crossAxisSpacing,
              childAspectRatio: lanGridMetrics.childAspectRatio,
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
    final i18n = ref.watch(appI18nProvider);
    if (_dlLoading) {
      return const [SliverFillRemaining(child: Center(child: CupertinoActivityIndicator()))];
    }
    if (_dlTasks.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Text(i18n.s.serverDlQueueEmpty, style: TextStyle(color: LiquidTokens.muted(context))),
          ),
        ),
      ];
    }
    return [
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: isDesktopLayout(context)
            ? SliverLayoutBuilder(
                builder: (ctx, constraints) {
                  final cols = constraints.crossAxisExtent >= 1060
                      ? 3
                      : (constraints.crossAxisExtent >= 560 ? 2 : 1);
                  return SliverGrid.builder(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cols,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                      mainAxisExtent: 82,
                    ),
                    itemCount: _dlTasks.length,
                itemBuilder: (ctx, idx) {
                  final t = _dlTasks[idx];
                  final active = t.status == 'running' || t.status == 'pending';
                  return LiquidSolidCard(
                    borderRadius: 12,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                t.title.isEmpty ? 'JM${t.albumId}' : i18n.td(t.title),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                i18n.fmt(i18n.s.serverDlMetaTpl, {
                                  'status': t.status.toUpperCase(),
                                  'progress': t.progress,
                                  'done': t.completedCount,
                                  'total': t.totalCount,
                                }),
                                style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(ctx)),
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
                            child: Text(i18n.s.cancel, style: const TextStyle(fontSize: 12.5)),
                          )
                        else ...[
                          if (t.status == 'failed' || t.status == 'cancelled')
                            CupertinoButton(
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              onPressed: () async {
                                await ref.read(hybridControllerProvider.notifier).lanSource.retryServerDownload(t.taskId);
                                _loadDownloads();
                              },
                              child: Text(i18n.s.retry, style: const TextStyle(fontSize: 12.5)),
                            ),
                          CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            onPressed: () async {
                              await ref.read(hybridControllerProvider.notifier).lanSource.deleteServerDownload(t.taskId);
                              _loadDownloads();
                            },
                            child: const Icon(CupertinoIcons.trash, size: 16, color: CupertinoColors.systemRed),
                          ),
                        ],
                      ],
                    ),
                  );
                },
                  );
                },
              )
            : SliverList.builder(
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
                            t.title.isEmpty ? 'JM${t.albumId}' : i18n.td(t.title),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            i18n.fmt(i18n.s.serverDlMetaTpl, {
                              'status': t.status.toUpperCase(),
                              'progress': t.progress,
                              'done': t.completedCount,
                              'total': t.totalCount,
                            }),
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
                        child: Text(i18n.s.cancel, style: const TextStyle(fontSize: 13)),
                      )
                    else ...[
                      if (t.status == 'failed' || t.status == 'cancelled')
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          onPressed: () async {
                            await ref.read(hybridControllerProvider.notifier).lanSource.retryServerDownload(t.taskId);
                            _loadDownloads();
                          },
                          child: Text(i18n.s.retry, style: const TextStyle(fontSize: 13)),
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

class _OfflineTaskTile extends ConsumerWidget {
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
  Widget build(BuildContext context, WidgetRef ref) {
    final i18n = ref.watch(appI18nProvider);
    final statusLabel = switch (task.status) {
      OfflineTaskStatus.running => task.totalPages > 0
          ? i18n.fmt(i18n.s.taskStatusRunningTpl, {
              'pct': task.progressPercent,
              'done': task.completedPages,
              'total': task.totalPages,
            })
          : i18n.s.taskFetchingChapter,
      OfflineTaskStatus.queued => i18n.s.taskQueuedWaiting,
      OfflineTaskStatus.paused => task.totalPages > 0
          ? i18n.fmt(i18n.s.taskPausedTpl, {'done': task.completedPages, 'total': task.totalPages})
          : i18n.s.paused,
      OfflineTaskStatus.failed => i18n.fmt(i18n.s.taskFailedTpl, {'err': task.error ?? i18n.s.failed}),
      OfflineTaskStatus.completed => i18n.s.taskCompleted,
      OfflineTaskStatus.cancelled => i18n.s.taskCancelled,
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
                      compact
                          ? i18n.td(task.chapterTitle)
                          : '${i18n.td(task.albumTitle)} · ${i18n.td(task.chapterTitle)}',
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
                  child: Text(i18n.s.pause, style: const TextStyle(fontSize: 12.5)),
                )
              else if (task.status == OfflineTaskStatus.paused || task.status == OfflineTaskStatus.failed)
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  minimumSize: const Size(28, 28),
                  onPressed: onResume,
                  child: Text(
                    task.status == OfflineTaskStatus.failed ? i18n.s.retry : i18n.s.resumeAction,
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
