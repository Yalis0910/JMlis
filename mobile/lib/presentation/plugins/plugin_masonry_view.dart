import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../plugins/models/plugin_models.dart';
import '../../plugins/storage/plugin_library_store.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import 'plugin_ui_primitives.dart';
import 'plugin_widgets.dart';

/// Pure-Flutter shortest-column waterfall (Masonry) Sliver styled as a
/// **frameless editorial gallery** (light rounded art + soft shadow + minimal
/// 2-line outside caption + desktop hover glass quick-action overlay).
///
/// Preserves real `coverAspect` (clamped to `[0.45, 2.2]`) with zero
/// third-party dependencies.
class PluginMasonrySliver extends ConsumerWidget {
  final InstalledPluginRecord plugin;
  final List<PluginWorkItem> items;
  final PluginFeedDef? activeFeed;
  final AppI18n i18n;
  final int gridColumns;
  final bool desktop;
  final bool isLocalShelfMode;
  final bool isBlurPrivacy;
  final bool showMediaBadge;
  final ValueChanged<int> onTapItem;
  final ValueChanged<int>? onOpenDetail;
  final ValueChanged<PluginWorkItem>? onRemoveLocalFavorite;

  const PluginMasonrySliver({
    super.key,
    required this.plugin,
    required this.items,
    required this.i18n,
    required this.gridColumns,
    required this.desktop,
    required this.isLocalShelfMode,
    required this.isBlurPrivacy,
    required this.showMediaBadge,
    required this.onTapItem,
    this.activeFeed,
    this.onOpenDetail,
    this.onRemoveLocalFavorite,
  });

  static double clampAspect(double? raw) {
    if (raw == null || !raw.isFinite || raw <= 0) return 0.75;
    return raw.clamp(0.45, 2.2);
  }

  static List<List<int>> distributeToShortestColumns(
    List<PluginWorkItem> items,
    int columnCount,
  ) {
    final safeCols = columnCount < 1 ? 1 : columnCount;
    final columns = List.generate(safeCols, (_) => <int>[]);
    final heights = List<double>.filled(safeCols, 0.0);
    for (var i = 0; i < items.length; i++) {
      var minCol = 0;
      for (var c = 1; c < safeCols; c++) {
        if (heights[c] < heights[minCol]) minCol = c;
      }
      columns[minCol].add(i);
      final aspect = clampAspect(
        items[i].coverAspect ??
            (items[i].media.isNotEmpty ? items[i].media.first.aspect : null),
      );
      // Approximate normalized height = image aspect inverse + caption budget.
      heights[minCol] += (1.0 / aspect) + 0.32;
    }
    return columns;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final viewportWidth = MediaQuery.sizeOf(context).width;
    final libState = ref.watch(pluginLibraryProvider);

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(desktop ? 0 : 12, 6, desktop ? 0 : 12, 18),
      sliver: SliverLayoutBuilder(
        builder: (ctx, constraints) {
          final crossCount = desktop
              ? resolveComicGridColumnsForContentWidth(
                  constraints.crossAxisExtent,
                  gridColumns,
                )
              : resolveComicGridColumnsForWidth(viewportWidth, gridColumns);
          final gap = crossCount >= 4 ? 10.0 : 12.0;
          final verticalGap = crossCount >= 4 ? 14.0 : 16.0;
          final columns = distributeToShortestColumns(items, crossCount);

          return SliverToBoxAdapter(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var col = 0; col < columns.length; col++) ...[
                  if (col > 0) SizedBox(width: gap),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var k = 0; k < columns[col].length; k++) ...[
                          if (k > 0) SizedBox(height: verticalGap),
                          _buildMasonryCard(
                            context,
                            ref,
                            columns[col][k],
                            items[columns[col][k]],
                            crossCount >= 4,
                            libState.isFavorite(plugin.key, items[columns[col][k]].id),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildMasonryCard(
    BuildContext context,
    WidgetRef ref,
    int index,
    PluginWorkItem item,
    bool compact,
    bool isFav,
  ) {
    final isDark = LiquidTokens.isDark(context);
    final itemType = resolvePluginWorkMediaType(
      manifest: plugin.manifest,
      preview: item,
      feed: activeFeed,
    );
    final aspect = clampAspect(
      item.coverAspect ??
          (item.media.isNotEmpty ? item.media.first.aspect : null),
    );
    final coverUrl = item.cover.isNotEmpty
        ? item.cover
        : (item.media.isNotEmpty ? item.media.first.displayPreview : '');
    final author = item.effectiveAuthorName;
    final likes = item.effectiveLikesLabel;
    final radius = compact ? 10.0 : 12.0;
    final hasBottomBadge = item.duration.isNotEmpty;

    return PluginInteractiveCard(
      key: ValueKey('masonry_card_${item.id}'),
      borderless: true,
      enablePressSpring: !desktop,
      onTap: () => onTapItem(index),
      builder: (ctx, hovered) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Frameless art surface: soft elevation + hairline rim + subtle hover zoom
            AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF0C171B).withValues(
                      alpha: hovered && desktop
                          ? (isDark ? 0.50 : 0.16)
                          : (isDark ? 0.30 : 0.08),
                    ),
                    blurRadius: hovered && desktop ? 22 : 12,
                    offset: Offset(0, hovered && desktop ? 9 : 4),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(radius),
                child: AspectRatio(
                  aspectRatio: aspect,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: LiquidTokens.elevated(ctx),
                      border: Border.all(
                        color: CupertinoColors.white.withValues(
                          alpha: isDark ? 0.08 : 0.35,
                        ),
                        width: 0.6,
                      ),
                      borderRadius: BorderRadius.circular(radius),
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        AnimatedScale(
                          scale: (hovered && desktop) ? 1.035 : 1.0,
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOutCubic,
                          child: PluginCoverImage(
                            pluginKey: plugin.key,
                            url: coverUrl,
                            borderRadius: 0,
                            fit: BoxFit.cover,
                            allowPreview: !compact,
                            fallbackIcon: pluginMediaTypeIcon(itemType),
                          ),
                        ),
                        if (hasBottomBadge || (hovered && desktop))
                          PluginCoverScrim(
                            height: hovered && desktop ? 52 : 36,
                            bottomAlpha: hovered && desktop ? 0.65 : 0.56,
                          ),
                        if (showMediaBadge)
                          Positioned(
                            top: 7,
                            left: 7,
                            child: IgnorePointer(
                              child: PluginMediaTypeBadge(
                                mediaType: itemType,
                                compact: true,
                                overlay: true,
                              ),
                            ),
                          ),
                        if (item.pages != null && item.pages! > 1)
                          Positioned(
                            top: 7,
                            right: (isLocalShelfMode || (desktop && hovered)) ? 36 : 7,
                            child: IgnorePointer(
                              child: PluginBadgePill(
                                label: '${item.pages}P',
                                compact: true,
                                darkOverlay: true,
                              ),
                            ),
                          ),
                        if (item.duration.isNotEmpty)
                          Positioned(
                            right: (isBlurPrivacy && !compact) ? 40 : 7,
                            bottom: (isBlurPrivacy && !compact) ? 8 : 7,
                            child: IgnorePointer(
                              child: PluginCoverDurationBadge(duration: item.duration),
                            ),
                          ),
                        if (isLocalShelfMode && onRemoveLocalFavorite != null)
                          Positioned(
                            top: 7,
                            right: 7,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => onRemoveLocalFavorite!(item),
                              child: Container(
                                width: 24,
                                height: 24,
                                decoration: BoxDecoration(
                                  color: const Color(0xB30F1920),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: CupertinoColors.white.withValues(alpha: 0.24),
                                    width: 0.6,
                                  ),
                                ),
                                alignment: Alignment.center,
                                child: const Icon(
                                  CupertinoIcons.xmark,
                                  size: 11.5,
                                  color: CupertinoColors.white,
                                ),
                              ),
                            ),
                          )
                        else if (desktop) ...[
                          // Quick bookmark glass overlay on hover
                          Positioned(
                            top: 7,
                            right: 7,
                            child: AnimatedOpacity(
                              opacity: hovered ? 1.0 : 0.0,
                              duration: const Duration(milliseconds: 160),
                              child: IgnorePointer(
                                ignoring: !hovered,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => unawaited(
                                    ref.read(pluginLibraryProvider.notifier).toggleFavorite(
                                          sourceKey: plugin.key,
                                          workId: item.id,
                                          mediaType: itemType,
                                          title: item.title,
                                          cover: coverUrl,
                                          authors: item.authors.isNotEmpty
                                              ? item.authors
                                              : (author.isNotEmpty ? [author] : const []),
                                          category: item.category,
                                        ),
                                  ),
                                  child: Container(
                                    width: 26,
                                    height: 26,
                                    decoration: BoxDecoration(
                                      color: const Color(0xB80F1920),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: CupertinoColors.white.withValues(alpha: 0.28),
                                        width: 0.6,
                                      ),
                                    ),
                                    alignment: Alignment.center,
                                    child: Icon(
                                      isFav
                                          ? CupertinoIcons.bookmark_fill
                                          : CupertinoIcons.bookmark,
                                      size: 12.5,
                                      color: isFav
                                          ? LiquidTokens.lightIce
                                          : CupertinoColors.white,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          // Quick "详情" pill on bottom-left on hover
                          if (onOpenDetail != null)
                            Positioned(
                              left: 7,
                              bottom: 7,
                              child: AnimatedOpacity(
                                opacity: hovered ? 1.0 : 0.0,
                                duration: const Duration(milliseconds: 160),
                                child: IgnorePointer(
                                  ignoring: !hovered,
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => onOpenDetail!(index),
                                    child: const PluginBadgePill(
                                      label: '详情',
                                      icon: CupertinoIcons.info_circle,
                                      compact: true,
                                      darkOverlay: true,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // Minimal outside 2-line caption
            if (item.title.isNotEmpty) ...[
              const SizedBox(height: 7),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Text(
                  i18n.td(item.title),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: compact ? 11.5 : 12.5,
                    fontWeight: FontWeight.w600,
                    height: 1.28,
                    color: LiquidTokens.ink(ctx),
                  ),
                ),
              ),
            ],
            if (author.isNotEmpty || likes.isNotEmpty) ...[
              const SizedBox(height: 3.5),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Row(
                  children: [
                    if (author.isNotEmpty)
                      Expanded(
                        child: Text(
                          i18n.td(author),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: compact ? 10 : 11,
                            color: LiquidTokens.muted(ctx),
                          ),
                        ),
                      )
                    else
                      const Spacer(),
                    if (likes.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Icon(
                        CupertinoIcons.heart_fill,
                        size: compact ? 9.5 : 10.5,
                        color: LiquidTokens.muted(ctx).withValues(alpha: 0.78),
                      ),
                      const SizedBox(width: 2.5),
                      Text(
                        likes,
                        style: TextStyle(
                          fontSize: compact ? 10 : 10.5,
                          fontWeight: FontWeight.w500,
                          color: LiquidTokens.muted(ctx),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}
