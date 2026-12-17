import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/liquid_glass.dart';
import 'novel_list_screen.dart';
import 'novel_reader_screen.dart';

class NovelDetailScreen extends ConsumerStatefulWidget {
  final String novelId;

  const NovelDetailScreen({super.key, required this.novelId});

  @override
  ConsumerState<NovelDetailScreen> createState() => _NovelDetailScreenState();
}

class _NovelDetailScreenState extends ConsumerState<NovelDetailScreen> {
  NovelDetailModel? _detail;
  List<CommentItemModel> _comments = const [];
  bool _loading = true;
  bool _reverse = false;
  bool _busy = false;
  bool _localFavBusy = false;
  List<String> _localShelfIds = const [];
  String? _error;
  final TextEditingController _commentCtrl = TextEditingController();

  String get _localShelfKey => 'novel:${widget.novelId}';

  String _sanitizeShelfCoverUrl(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return '';
    final uri = Uri.tryParse(clean);
    if (uri != null && uri.path == '/api/v2/media/asset') {
      final target = uri.queryParameters['url'];
      if (target != null && target.isNotEmpty) {
        return '/api/v2/media/asset?url=${Uri.encodeQueryComponent(target)}';
      }
    }
    return clean;
  }

  void _showErrorDialog(Object err) {
    if (!mounted) return;
    final i18n = ref.read(appI18nProvider);
    showCupertinoDialog<void>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.favOpFailed),
        content: Text('$err'.replaceFirst('Exception: ', '')),
        actions: [
          CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx)),
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
      _loadLocalShelfStatus();
    });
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
        coverUrl: _sanitizeShelfCoverUrl(d.coverUrl),
        tags: d.tags,
        defaultShelfName: i18n.s.defaultLocalFavShelfName,
      );
      if (mounted) {
        setState(() => _localShelfIds = res.shelfIds);
      }
    } catch (e) {
      _showErrorDialog(e);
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
      coverUrl: _sanitizeShelfCoverUrl(d.coverUrl),
      tags: d.tags,
      onShelfIdsChanged: (ids) {
        if (mounted) setState(() => _localShelfIds = ids);
      },
    );
    if (mounted) {
      setState(() => _localShelfIds = updated);
    }
  }

  @override
  void dispose() {
    _commentCtrl.dispose();
    super.dispose();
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
      final cmts = await src.getNovelComments(widget.novelId).catchError((_) => const <CommentItemModel>[]);
      if (mounted) {
        setState(() {
          _detail = d;
          _comments = cmts.isNotEmpty ? cmts : d.comments;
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

  Future<void> _toggleLike() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ref.read(hybridControllerProvider.notifier).activeSource.toggleNovelLike(widget.novelId);
      await _load(silent: true);
    } catch (e) {
      _showErrorDialog(e);
    } finally {
      if (mounted) setState(() => _busy = false);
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

  Future<void> _toggleFav() async {
    if (_busy) return;
    final i18n = ref.read(appI18nProvider);
    final isFav = _detail?.isFavorite == true;
    setState(() => _busy = true);
    try {
      final src = ref.read(hybridControllerProvider.notifier).activeSource;
      final favPage = await src.getNovelFavorites(page: 1).catchError((_) => const NovelFavoritesPageResult());
      if (!mounted) return;

      if (isFav) {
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
          if (action == null) return;
          if (action == 'move') {
            if (!mounted) return;
            final chosen = await _pickCloudFolder(favPage.folders, title: i18n.s.chooseTargetCloudFolder);
            if (chosen == null) return;
            await src.toggleNovelFavorite(widget.novelId, folderId: chosen);
            await _load(silent: true);
            return;
          }
        }
        await src.toggleNovelFavorite(widget.novelId);
        await _load(silent: true);
      } else {
        String? folderId;
        if (favPage.folders.isNotEmpty && mounted) {
          final chosen = await _pickCloudFolder(favPage.folders);
          if (chosen == null) return;
          folderId = chosen;
        }
        await src.toggleNovelFavorite(widget.novelId, folderId: folderId);
        await _load(silent: true);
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
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendComment() async {
    final text = _commentCtrl.text.trim();
    if (text.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      await ref.read(hybridControllerProvider.notifier).activeSource.postNovelComment(widget.novelId, text);
      _commentCtrl.clear();
      await _load(silent: true);
    } catch (e) {
      _showErrorDialog(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final isLoggedIn = ref.watch(hybridControllerProvider.select((s) => s.account.isLoggedIn));

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      navigationBar: CupertinoNavigationBar(
        middle: Text(_detail != null ? i18n.td(_detail!.name) : i18n.s.novelsTitle),
        backgroundColor: LiquidTokens.tintedGlassFill(context),
      ),
      child: SafeArea(
        child: _loading
            ? const Center(child: CupertinoActivityIndicator())
            : _error != null || _detail == null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error ?? i18n.fmt(i18n.s.loadFailedTpl, {'msg': ''}), textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          CupertinoButton.filled(onPressed: _load, child: Text(i18n.s.reload)),
                        ],
                      ),
                    ),
                  )
                : Builder(
                    builder: (ctx) {
                      final d = _detail!;
                      final ordered = _reverse ? d.chapters.reversed.toList() : d.chapters;
                      return ListView(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
                        children: [
                          LiquidSolidCard(
                            borderRadius: 22,
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    ModernCoverImage(
                                      coverUrl: d.coverUrl,
                                      fallbacks: d.coverFallbacks,
                                      headers: d.coverHeaders,
                                      width: 96,
                                      height: 132,
                                      borderRadius: 14,
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                            decoration: BoxDecoration(
                                              color: LiquidTokens.accentSoft(ctx),
                                              borderRadius: BorderRadius.circular(999),
                                            ),
                                            child: Text(
                                              d.serialStatus.isNotEmpty
                                                  ? i18n.td(d.serialStatus)
                                                  : (d.isEnd ? i18n.s.novelStatusEnded : i18n.s.novelStatusOngoing),
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                                color: LiquidTokens.accentStrong(ctx),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(height: 6),
                                          Text(
                                            i18n.td(d.name),
                                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                                          ),
                                          if (d.author.isNotEmpty) ...[
                                            const SizedBox(height: 4),
                                            Text(
                                              i18n.td(d.author),
                                              style: TextStyle(fontSize: 13, color: LiquidTokens.muted(ctx)),
                                            ),
                                          ],
                                          const SizedBox(height: 6),
                                          Text(
                                            '${i18n.fmt(i18n.s.viewsCountTpl, {'count': d.totalViews})} · ${i18n.fmt(i18n.s.likesCountTpl, {'count': d.likes})}',
                                            style: TextStyle(fontSize: 12, color: LiquidTokens.muted(ctx)),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                if (d.tags.isNotEmpty) ...[
                                  const SizedBox(height: 12),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      for (final tag in d.tags)
                                        LiquidSoftTag(
                                          label: '#${i18n.td(tag)}',
                                          active: false,
                                          compact: true,
                                          onTap: () => Navigator.of(context).push(
                                            CupertinoPageRoute(builder: (_) => NovelListScreen(initialQuery: tag)),
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                                if (d.description.isNotEmpty) ...[
                                  const SizedBox(height: 12),
                                  Text(
                                    i18n.td(d.description),
                                    style: TextStyle(fontSize: 13.5, height: 1.5, color: LiquidTokens.ink(ctx)),
                                  ),
                                ],
                                const SizedBox(height: 14),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    if (d.chapters.isNotEmpty)
                                      CupertinoButton.filled(
                                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                                        onPressed: () => Navigator.of(context, rootNavigator: true).push(
                                          CupertinoPageRoute(
                                            builder: (_) => NovelReaderScreen(
                                              novelId: d.id,
                                              chapterId: d.chapters.first.ncid,
                                              novelTitle: d.name,
                                              chapters: d.chapters,
                                            ),
                                          ),
                                        ),
                                        child: Text(i18n.s.startReading),
                                      ),
                                    if (isLoggedIn) ...[
                                      CupertinoButton(
                                        color: LiquidTokens.elevated(ctx),
                                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                        onPressed: _busy ? null : _toggleLike,
                                        child: Text(
                                          '👍 ${d.likes}',
                                          style: TextStyle(color: LiquidTokens.ink(ctx), fontSize: 13.5),
                                        ),
                                      ),
                                      CupertinoButton(
                                        color: d.isFavorite == true
                                            ? LiquidTokens.accentSoft(ctx)
                                            : LiquidTokens.elevated(ctx),
                                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                        onPressed: _busy ? null : _toggleFav,
                                        child: Icon(
                                          d.isFavorite == true ? CupertinoIcons.heart_fill : CupertinoIcons.heart,
                                          size: 18,
                                          color: d.isFavorite == true
                                              ? CupertinoColors.systemPink
                                              : LiquidTokens.ink(ctx),
                                        ),
                                      ),
                                    ],
                                    GestureDetector(
                                      onLongPress: () => _openLocalShelfPicker(d),
                                      child: CupertinoButton(
                                        color: _localShelfIds.isNotEmpty
                                            ? const Color(0xFFF59E0B).withValues(alpha: 0.16)
                                            : LiquidTokens.elevated(ctx),
                                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                        onPressed: _localFavBusy ? null : () => _handleLocalFavTap(d),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (_localFavBusy)
                                              const CupertinoActivityIndicator(radius: 7)
                                            else
                                              Icon(
                                                _localShelfIds.isNotEmpty ? CupertinoIcons.star_fill : CupertinoIcons.star,
                                                size: 17,
                                                color: _localShelfIds.isNotEmpty
                                                    ? const Color(0xFFD97706)
                                                    : LiquidTokens.ink(ctx),
                                              ),
                                            const SizedBox(width: 4),
                                            Text(
                                              _localShelfIds.length > 1
                                                  ? i18n.fmt(i18n.s.localFavSavedCountTpl, {'count': _localShelfIds.length})
                                                  : i18n.s.localFavBtn,
                                              style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w600,
                                                color: _localShelfIds.isNotEmpty
                                                    ? const Color(0xFFD97706)
                                                    : LiquidTokens.ink(ctx),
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
                          ),
                          const SizedBox(height: 18),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                i18n.fmt(i18n.s.novelChaptersCountTpl, {'count': d.chapters.length}),
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                              ),
                              CupertinoButton(
                                padding: EdgeInsets.zero,
                                onPressed: () => setState(() => _reverse = !_reverse),
                                child: Text(_reverse ? i18n.s.forwardOrder : i18n.s.reverseOrder, style: const TextStyle(fontSize: 13)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          for (final ch in ordered)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: LiquidSpringControl(
                                onTap: () => Navigator.of(context, rootNavigator: true).push(
                                  CupertinoPageRoute(
                                    builder: (_) => NovelReaderScreen(
                                      novelId: d.id,
                                      chapterId: ch.ncid,
                                      novelTitle: d.name,
                                      chapters: d.chapters,
                                    ),
                                  ),
                                ),
                                child: LiquidSolidCard(
                                  borderRadius: 14,
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          i18n.td(ch.title),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                                        ),
                                      ),
                                      Icon(CupertinoIcons.chevron_forward, size: 15, color: LiquidTokens.muted(ctx)),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          const SizedBox(height: 16),
                          Text(
                            i18n.s.novelComments,
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                          ),
                          if (isLoggedIn) ...[
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: CupertinoTextField(
                                    controller: _commentCtrl,
                                    placeholder: i18n.s.commentPlaceholder,
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                CupertinoButton.filled(
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                  onPressed: _busy ? null : _sendComment,
                                  child: Text(i18n.s.send, style: const TextStyle(fontSize: 13)),
                                ),
                              ],
                            ),
                          ],
                          const SizedBox(height: 10),
                          for (final c in _comments)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: CommentCardTile(comment: c),
                            ),
                        ],
                      );
                    },
                  ),
      ),
    );
  }
}
