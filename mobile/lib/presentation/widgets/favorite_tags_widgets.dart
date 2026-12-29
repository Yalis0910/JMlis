import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../theme/liquid_glass_theme.dart';
import 'comic_widgets.dart';
import 'desktop_ui.dart';
import 'liquid_glass.dart';

bool isTagMatched(String a, String b, AppI18n i18n) {
  return isSameCanonicalTag(a, b);
}

Future<void> handleCollectTagAction(
  BuildContext context,
  WidgetRef ref,
  String rawTag, {
  void Function(String tag)? onSearchTag,
}) async {
  final clean = rawTag.trim();
  if (clean.isEmpty) return;
  final i18n = ref.read(appI18nProvider);
  final hybrid = ref.read(hybridControllerProvider);
  final ctrl = ref.read(hybridControllerProvider.notifier);

  final inLocal = hybrid.settings.localFavoriteTags.any((t) => isTagMatched(t, clean, i18n));
  if (!hybrid.account.isLoggedIn && !inLocal) {
    await ctrl.addLocalFavoriteTag(clean);
    if (context.mounted) {
      await showCupertinoDialog<void>(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: Text('#${i18n.td(clean)}'),
          content: Text(i18n.s.tagsToastLocalAdded),
          actions: [
            CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: () => Navigator.pop(ctx),
              child: Text(i18n.s.ok),
            ),
          ],
        ),
      );
    }
    return;
  }

  await showTagCollectSheet(
    context,
    ref,
    clean,
    onSearchTag: onSearchTag != null ? () => onSearchTag(clean) : null,
  );
}

Future<void> showTagCollectSheet(
  BuildContext context,
  WidgetRef ref,
  String rawTag, {
  VoidCallback? onSearchTag,
}) async {
  final cleanTag = rawTag.trim();
  if (cleanTag.isEmpty) return;

  await showAdaptiveSheet<void>(
    context: context,
    maxWidth: 460,
    builder: (sheetCtx) => _TagCollectModalSheet(
      rawTag: cleanTag,
      onSearchTag: onSearchTag,
    ),
  );
}

class _TagCollectModalSheet extends ConsumerStatefulWidget {
  final String rawTag;
  final VoidCallback? onSearchTag;

  const _TagCollectModalSheet({
    required this.rawTag,
    this.onSearchTag,
  });

  @override
  ConsumerState<_TagCollectModalSheet> createState() => _TagCollectModalSheetState();
}

class _TagCollectModalSheetState extends ConsumerState<_TagCollectModalSheet> {
  bool _cloudBusy = false;

  Future<void> _toggleCloud(bool nextOn, String? existingCloudTag) async {
    if (_cloudBusy) return;
    final i18n = ref.read(appI18nProvider);
    final ctrl = ref.read(hybridControllerProvider.notifier);
    setState(() => _cloudBusy = true);
    try {
      if (nextOn) {
        await ctrl.addCloudFavoriteTag(widget.rawTag);
      } else {
        await ctrl.removeCloudFavoriteTag(existingCloudTag ?? widget.rawTag);
      }
    } catch (e) {
      if (mounted) {
        await showCupertinoDialog<void>(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: Text(i18n.s.favOpFailed),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [
              CupertinoDialogAction(
                onPressed: () => Navigator.pop(ctx),
                child: Text(i18n.s.ok),
              ),
            ],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _cloudBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final isLoggedIn = ref.watch(hybridControllerProvider.select((s) => s.account.isLoggedIn));
    final cloudFavoriteTags = ref.watch(hybridControllerProvider.select((s) => s.cloudFavoriteTags));
    final localFavoriteTags = ref.watch(hybridControllerProvider.select((s) => s.settings.localFavoriteTags));
    final blockedTags = ref.watch(hybridControllerProvider.select((s) => s.settings.blockedTags));
    final ctrl = ref.read(hybridControllerProvider.notifier);

    String? matchedCloud;
    for (final item in cloudFavoriteTags) {
      if (isTagMatched(item.tag, widget.rawTag, i18n)) {
        matchedCloud = item.tag;
        break;
      }
    }

    String? matchedLocal;
    for (final item in localFavoriteTags) {
      if (isTagMatched(item, widget.rawTag, i18n)) {
        matchedLocal = item;
        break;
      }
    }

    final String? matchedBlockRule = findMatchingBlockRule(
      blockedTags,
      widget.rawTag,
      BlockRuleScope.tag,
    );

    final isDialog = isAdaptiveDialogPresentation(context);
    final inner = SafeArea(
      top: false,
      child: Padding(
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
                    color: LiquidTokens.separator(context),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    i18n.fmt(i18n.s.tagsSheetTitleTpl, {'tag': i18n.td(widget.rawTag)}),
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                CupertinoButton(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(44, 32),
                  onPressed: () => Navigator.pop(context),
                  child: Text(i18n.s.done, style: TextStyle(color: LiquidTokens.accentStrong(context))),
                ),
              ],
            ),
            const SizedBox(height: 12),
            LiquidSolidCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  CupertinoListTile(
                    leading: Icon(CupertinoIcons.cloud, color: LiquidTokens.accent(context)),
                    title: Text(i18n.s.tagsCloudOption),
                    subtitle: Text(
                      isLoggedIn ? i18n.s.tagsCloudOptionDesc : i18n.s.tagsLoginHint,
                      maxLines: 2,
                    ),
                    onTap: isLoggedIn ? null : () => showAccountLoginSheet(context, ref),
                    trailing: isLoggedIn
                        ? (_cloudBusy
                            ? const CupertinoActivityIndicator()
                            : CupertinoSwitch(
                                value: matchedCloud != null,
                                onChanged: (v) => _toggleCloud(v, matchedCloud),
                              ))
                        : Text(
                            i18n.s.tagsGoLogin,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: LiquidTokens.accentStrong(context),
                            ),
                          ),
                  ),
                  Container(height: 0.7, color: LiquidTokens.separator(context)),
                  CupertinoListTile(
                    leading: Icon(CupertinoIcons.bookmark, color: LiquidTokens.accent(context)),
                    title: Text(i18n.s.tagsLocalOption),
                    subtitle: Text(i18n.s.tagsLocalOptionDesc, maxLines: 2),
                    trailing: CupertinoSwitch(
                      value: matchedLocal != null,
                      onChanged: (v) {
                        if (v) {
                          ctrl.addLocalFavoriteTag(widget.rawTag);
                        } else {
                          ctrl.removeLocalFavoriteTag(matchedLocal ?? widget.rawTag);
                        }
                      },
                    ),
                  ),
                  Container(height: 0.7, color: LiquidTokens.separator(context)),
                  CupertinoListTile(
                    leading: const Icon(CupertinoIcons.nosign, color: CupertinoColors.destructiveRed),
                    title: Text(i18n.s.tagsBlockOption),
                    subtitle: Text(i18n.s.tagsBlockOptionDesc, maxLines: 2),
                    trailing: CupertinoSwitch(
                      value: matchedBlockRule != null,
                      onChanged: (v) {
                        if (v) {
                          final rule = formatScopedBlockRule(
                            widget.rawTag,
                            scope: BlockRuleScope.tag,
                          );
                          if (rule.isNotEmpty) ctrl.addBlockedTag(rule);
                        } else if (matchedBlockRule != null) {
                          ctrl.removeBlockedTag(matchedBlockRule);
                        }
                      },
                    ),
                  ),
                ],
              ),
            ),
            if (widget.onSearchTag != null) ...[
              const SizedBox(height: 14),
              CupertinoButton(
                color: LiquidTokens.elevated(context),
                borderRadius: BorderRadius.circular(isDialog ? 10 : 999),
                onPressed: () {
                  Navigator.pop(context);
                  widget.onSearchTag?.call();
                },
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(CupertinoIcons.search, size: 16, color: LiquidTokens.ink(context)),
                    const SizedBox(width: 6),
                    Text(
                      i18n.s.tagsSearchThisTag,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: LiquidTokens.ink(context),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
    if (isDialog) return inner;
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
      child: LiquidGlassSurface(
        variant: LiquidGlassVariant.tinted,
        borderRadius: LiquidTokens.radiusSheet,
        child: inner,
      ),
    );
  }
}

Future<void> showExploreTagsHubSheet(
  BuildContext context, {
  required List<CategoryBlockItem> tagBlocks,
  required void Function(String tag) onSelectTag,
  VoidCallback? onRequestLogin,
}) async {
  await showAdaptiveSheet<void>(
    context: context,
    useRootNavigator: true,
    maxWidth: 680,
    builder: (sheetCtx) => _ExploreTagsHubSheet(
      tagBlocks: tagBlocks,
      onSelectTag: onSelectTag,
      onRequestLogin: onRequestLogin,
    ),
  );
}

class _ExploreTagsHubSheet extends ConsumerStatefulWidget {
  final List<CategoryBlockItem> tagBlocks;
  final void Function(String tag) onSelectTag;
  final VoidCallback? onRequestLogin;

  const _ExploreTagsHubSheet({
    required this.tagBlocks,
    required this.onSelectTag,
    this.onRequestLogin,
  });

  @override
  ConsumerState<_ExploreTagsHubSheet> createState() => _ExploreTagsHubSheetState();
}

class _ExploreTagsHubSheetState extends ConsumerState<_ExploreTagsHubSheet> {
  bool _managing = false;
  bool _cloudBusy = false;
  final TextEditingController _addCtrl = TextEditingController();

  Future<void> _runCloudAction(Future<void> Function() action) async {
    if (_cloudBusy) return;
    setState(() => _cloudBusy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) {
        final i18n = ref.read(appI18nProvider);
        await showCupertinoDialog<void>(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: Text(i18n.s.favOpFailed),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [
              CupertinoDialogAction(
                onPressed: () => Navigator.pop(ctx),
                child: Text(i18n.s.ok),
              ),
            ],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _cloudBusy = false);
    }
  }

  @override
  void dispose() {
    _addCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final isLoggedIn = ref.watch(hybridControllerProvider.select((s) => s.account.isLoggedIn));
    final cloudTags = ref.watch(hybridControllerProvider.select((s) => s.cloudFavoriteTags));
    final cloudFavoriteTagsLoading = ref.watch(hybridControllerProvider.select((s) => s.cloudFavoriteTagsLoading));
    final localTags = ref.watch(hybridControllerProvider.select((s) => s.settings.localFavoriteTags));
    final ctrl = ref.read(hybridControllerProvider.notifier);
    final media = MediaQuery.of(context);
    final availableHeight = (media.size.height - media.viewInsets.bottom).clamp(240.0, media.size.height);
    final maxSheetHeight = (availableHeight * 0.86).clamp(240.0, media.size.height * 0.84);

    final isDialog = isAdaptiveDialogPresentation(context);
    final innerContent = SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(18, isDialog ? 16 : 12, 18, 18),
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
                    color: LiquidTokens.separator(context),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            Row(
              children: [
                      Expanded(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              i18n.s.tagsPanelTitle,
                              style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
                            ),
                            if (isLoggedIn)
                              _TagCountBadge(
                                label: i18n.fmt(i18n.s.tagsCloudBadgeTpl, {'count': cloudTags.length}),
                                accent: true,
                              ),
                            _TagCountBadge(
                              label: i18n.fmt(i18n.s.tagsLocalBadgeTpl, {'count': localTags.length}),
                              accent: false,
                            ),
                          ],
                        ),
                      ),
                      if (isLoggedIn)
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          minimumSize: const Size(32, 32),
                          onPressed: cloudFavoriteTagsLoading
                              ? null
                              : () => ctrl.refreshCloudFavoriteTags(),
                          child: cloudFavoriteTagsLoading
                              ? const CupertinoActivityIndicator(radius: 8)
                              : Icon(CupertinoIcons.refresh, size: 16, color: LiquidTokens.muted(context)),
                        ),
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        minimumSize: const Size(44, 30),
                        color: _managing ? LiquidTokens.scene(context) : LiquidTokens.solid(context),
                        borderRadius: BorderRadius.circular(999),
                        onPressed: () => setState(() => _managing = !_managing),
                        child: Text(
                          _managing ? i18n.s.done : i18n.s.tagsManage,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: _managing ? CupertinoColors.white : LiquidTokens.ink(context),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      CupertinoButton(
                        padding: const EdgeInsets.all(4),
                        minimumSize: const Size(30, 30),
                        onPressed: () => Navigator.pop(context),
                        child: Icon(
                          CupertinoIcons.xmark,
                          size: 16,
                          color: LiquidTokens.muted(context),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Flexible(
                    child: SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _FavoriteTagsBody(
                            managing: _managing,
                            cloudBusy: _cloudBusy,
                            addCtrl: _addCtrl,
                            onRunCloudAction: _runCloudAction,
                            onRequestLogin: widget.onRequestLogin,
                            onSelectTag: (tag) {
                              Navigator.pop(context);
                              widget.onSelectTag(tag);
                            },
                          ),
                          if (widget.tagBlocks.isNotEmpty) ...[
                            const SizedBox(height: 16),
                            Container(height: 0.7, color: LiquidTokens.separator(context)),
                            const SizedBox(height: 14),
                            Row(
                              children: [
                                Icon(
                                  CupertinoIcons.square_grid_2x2,
                                  size: 14,
                                  color: LiquidTokens.accentStrong(context),
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  '${i18n.s.tagBlocksTitle} (${widget.tagBlocks.length})',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: LiquidTokens.ink(context),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            for (final block in widget.tagBlocks) ...[
                              Padding(
                                padding: const EdgeInsets.only(bottom: 6),
                                child: Text(
                                  block.title.isNotEmpty
                                      ? i18n.td(block.title)
                                      : i18n.s.tagBlocksDefaultTitle,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: LiquidTokens.muted(context),
                                  ),
                                ),
                              ),
                              Wrap(
                                spacing: 7,
                                runSpacing: 7,
                                children: [
                                  for (final tag in block.tags)
                                    LiquidSoftTag(
                                      label: '#${i18n.td(tag)}',
                                      active: localTags.any((l) => isTagMatched(l, tag, i18n)) ||
                                          (isLoggedIn && cloudTags.any((c) => isTagMatched(c.tag, tag, i18n))),
                                      compact: true,
                                      pill: true,
                                      onTap: () {
                                        Navigator.pop(context);
                                        widget.onSelectTag(tag);
                                      },
                                      onLongPress: () => handleCollectTagAction(
                                        context,
                                        ref,
                                        tag,
                                        onSearchTag: (picked) {
                                          if (mounted) Navigator.pop(context);
                                          widget.onSelectTag(picked);
                                        },
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 12),
                            ],
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
    if (isDialog) return innerContent;
    return AnimatedPadding(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxSheetHeight),
        child: ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
          child: LiquidGlassSurface(
            variant: LiquidGlassVariant.tinted,
            borderRadius: LiquidTokens.radiusSheet,
            child: innerContent,
          ),
        ),
      ),
    );
  }
}

class _TagCountBadge extends StatelessWidget {
  final String label;
  final bool accent;

  const _TagCountBadge({required this.label, required this.accent});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: accent ? LiquidTokens.accentSoft(context) : LiquidTokens.solid(context),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: accent ? LiquidTokens.accentStrong(context) : LiquidTokens.muted(context),
        ),
      ),
    );
  }
}

class FavoriteTagsPanel extends ConsumerStatefulWidget {
  final void Function(String tag) onSelectTag;
  final VoidCallback? onRequestLogin;

  const FavoriteTagsPanel({
    super.key,
    required this.onSelectTag,
    this.onRequestLogin,
  });

  @override
  ConsumerState<FavoriteTagsPanel> createState() => _FavoriteTagsPanelState();
}

class _FavoriteTagsPanelState extends ConsumerState<FavoriteTagsPanel> {
  bool _expanded = true;
  bool _managing = false;
  bool _cloudBusy = false;
  final TextEditingController _addCtrl = TextEditingController();

  Future<void> _runCloudAction(Future<void> Function() action) async {
    if (_cloudBusy) return;
    setState(() => _cloudBusy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) {
        final i18n = ref.read(appI18nProvider);
        await showCupertinoDialog<void>(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: Text(i18n.s.favOpFailed),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [
              CupertinoDialogAction(
                onPressed: () => Navigator.pop(ctx),
                child: Text(i18n.s.ok),
              ),
            ],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _cloudBusy = false);
    }
  }

  @override
  void dispose() {
    _addCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final isLoggedIn = ref.watch(hybridControllerProvider.select((s) => s.account.isLoggedIn));
    final cloudTags = ref.watch(hybridControllerProvider.select((s) => s.cloudFavoriteTags));
    final cloudFavoriteTagsLoading = ref.watch(hybridControllerProvider.select((s) => s.cloudFavoriteTagsLoading));
    final localTags = ref.watch(hybridControllerProvider.select((s) => s.settings.localFavoriteTags));
    final ctrl = ref.read(hybridControllerProvider.notifier);

    return LiquidGlassSurface(
      variant: LiquidGlassVariant.tinted,
      borderRadius: LiquidTokens.radiusCard,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      i18n.s.tagsPanelTitle,
                      style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                    ),
                    if (isLoggedIn)
                      _TagCountBadge(
                        label: i18n.fmt(i18n.s.tagsCloudBadgeTpl, {'count': cloudTags.length}),
                        accent: true,
                      ),
                    _TagCountBadge(
                      label: i18n.fmt(i18n.s.tagsLocalBadgeTpl, {'count': localTags.length}),
                      accent: false,
                    ),
                  ],
                ),
              ),
              if (isLoggedIn && _expanded)
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: const Size(32, 32),
                  onPressed: cloudFavoriteTagsLoading ? null : () => ctrl.refreshCloudFavoriteTags(),
                  child: cloudFavoriteTagsLoading
                      ? const CupertinoActivityIndicator(radius: 8)
                      : Icon(CupertinoIcons.refresh, size: 16, color: LiquidTokens.muted(context)),
                ),
              if (_expanded)
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  minimumSize: const Size(44, 30),
                  color: _managing ? LiquidTokens.scene(context) : LiquidTokens.solid(context),
                  borderRadius: BorderRadius.circular(999),
                  onPressed: () => setState(() => _managing = !_managing),
                  child: Text(
                    _managing ? i18n.s.done : i18n.s.tagsManage,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: _managing ? CupertinoColors.white : LiquidTokens.ink(context),
                    ),
                  ),
                ),
              const SizedBox(width: 4),
              CupertinoButton(
                padding: const EdgeInsets.all(4),
                minimumSize: const Size(30, 30),
                onPressed: () => setState(() => _expanded = !_expanded),
                child: Icon(
                  _expanded ? CupertinoIcons.chevron_up : CupertinoIcons.chevron_down,
                  size: 16,
                  color: LiquidTokens.muted(context),
                ),
              ),
            ],
          ),
          if (_expanded) ...[
            const SizedBox(height: 10),
            _FavoriteTagsBody(
              managing: _managing,
              cloudBusy: _cloudBusy,
              addCtrl: _addCtrl,
              onRunCloudAction: _runCloudAction,
              onSelectTag: widget.onSelectTag,
              onRequestLogin: widget.onRequestLogin,
            ),
          ],
        ],
      ),
    );
  }
}

class _FavoriteTagsBody extends ConsumerWidget {
  final bool managing;
  final bool cloudBusy;
  final TextEditingController addCtrl;
  final Future<void> Function(Future<void> Function() action) onRunCloudAction;
  final void Function(String tag) onSelectTag;
  final VoidCallback? onRequestLogin;

  const _FavoriteTagsBody({
    required this.managing,
    required this.cloudBusy,
    required this.addCtrl,
    required this.onRunCloudAction,
    required this.onSelectTag,
    this.onRequestLogin,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final i18n = ref.watch(appI18nProvider);
    final isLoggedIn = ref.watch(hybridControllerProvider.select((s) => s.account.isLoggedIn));
    final cloudTags = ref.watch(hybridControllerProvider.select((s) => s.cloudFavoriteTags));
    final cloudFavoriteTagsLoading = ref.watch(hybridControllerProvider.select((s) => s.cloudFavoriteTagsLoading));
    final localTags = ref.watch(hybridControllerProvider.select((s) => s.settings.localFavoriteTags));
    final ctrl = ref.read(hybridControllerProvider.notifier);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isLoggedIn) ...[
          Row(
            children: [
              Icon(CupertinoIcons.cloud, size: 14, color: LiquidTokens.accentStrong(context)),
              const SizedBox(width: 5),
              Text(
                i18n.s.tagsCloudSection,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: LiquidTokens.muted(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (cloudTags.isEmpty && !cloudFavoriteTagsLoading)
            Text(
              i18n.s.tagsCloudEmpty,
              style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final item in cloudTags)
                  GestureDetector(
                    onTap: () => onSelectTag(item.tag),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                      decoration: BoxDecoration(
                        color: LiquidTokens.accentSoft(context),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            CupertinoIcons.cloud,
                            size: 12.5,
                            color: LiquidTokens.accentStrong(context),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '#${i18n.td(item.tag)}',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: LiquidTokens.accentStrong(context),
                            ),
                          ),
                          if (managing && !localTags.any((l) => isTagMatched(l, item.tag, i18n))) ...[
                            const SizedBox(width: 6),
                            GestureDetector(
                              onTap: () => ctrl.addLocalFavoriteTag(item.tag),
                              child: Icon(
                                CupertinoIcons.bookmark,
                                size: 14,
                                color: LiquidTokens.accentStrong(context),
                              ),
                            ),
                          ],
                          if (managing) ...[
                            const SizedBox(width: 6),
                            GestureDetector(
                              onTap: cloudBusy
                                  ? null
                                  : () => onRunCloudAction(() => ctrl.removeCloudFavoriteTag(item.tag)),
                              child: const Icon(
                                CupertinoIcons.xmark_circle_fill,
                                size: 15,
                                color: CupertinoColors.systemRed,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          const SizedBox(height: 12),
        ],
        Row(
          children: [
            Icon(CupertinoIcons.bookmark, size: 14, color: LiquidTokens.accentStrong(context)),
            const SizedBox(width: 5),
            Text(
              i18n.s.tagsLocalSection,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: LiquidTokens.muted(context),
              ),
            ),
            if (!isLoggedIn) ...[
              const Spacer(),
              if (onRequestLogin != null)
                GestureDetector(
                  onTap: onRequestLogin,
                  child: Text(
                    i18n.s.tagsGoLogin,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: LiquidTokens.accentStrong(context),
                    ),
                  ),
                ),
            ],
          ],
        ),
        if (!isLoggedIn) ...[
          const SizedBox(height: 4),
          Text(
            i18n.s.tagsLoginHint,
            style: TextStyle(fontSize: 11, color: LiquidTokens.muted(context)),
          ),
        ],
        if (managing) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: CupertinoTextField(
                  controller: addCtrl,
                  placeholder: i18n.s.tagsAddPlaceholder,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: LiquidTokens.solid(context),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  onSubmitted: (val) {
                    if (val.trim().isNotEmpty) {
                      ctrl.addLocalFavoriteTag(val);
                      addCtrl.clear();
                    }
                  },
                ),
              ),
              const SizedBox(width: 8),
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                color: LiquidTokens.scene(context),
                borderRadius: BorderRadius.circular(999),
                onPressed: () {
                  final clean = addCtrl.text.trim();
                  if (clean.isEmpty) return;
                  ctrl.addLocalFavoriteTag(clean);
                  addCtrl.clear();
                },
                child: Text(i18n.s.add, style: const TextStyle(color: CupertinoColors.white, fontSize: 12.5)),
              ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        if (localTags.isEmpty)
          Text(
            i18n.s.tagsLocalEmpty,
            style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final tag in localTags)
                GestureDetector(
                  onTap: () => onSelectTag(tag),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                    decoration: BoxDecoration(
                      color: LiquidTokens.accentSoft(context),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '#${i18n.td(tag)}',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: LiquidTokens.accentStrong(context),
                          ),
                        ),
                        if (managing &&
                            isLoggedIn &&
                            !cloudTags.any((c) => isTagMatched(c.tag, tag, i18n))) ...[
                          const SizedBox(width: 6),
                          GestureDetector(
                            onTap: cloudBusy ? null : () => onRunCloudAction(() => ctrl.addCloudFavoriteTag(tag)),
                            child: Icon(
                              CupertinoIcons.cloud_upload,
                              size: 14,
                              color: LiquidTokens.accentStrong(context),
                            ),
                          ),
                        ],
                        if (managing) ...[
                          const SizedBox(width: 6),
                          GestureDetector(
                            onTap: () => ctrl.removeLocalFavoriteTag(tag),
                            child: const Icon(
                              CupertinoIcons.xmark_circle_fill,
                              size: 15,
                              color: CupertinoColors.systemRed,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
          ),
      ],
    );
  }
}
