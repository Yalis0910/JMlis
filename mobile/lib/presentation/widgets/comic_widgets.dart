import 'dart:io';
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../detail/album_detail_screen.dart';
import '../reader/reader_screen.dart';
import '../theme/liquid_glass_theme.dart';
import 'liquid_glass.dart';

Future<void> openAlbumDetailScreen(
  BuildContext context,
  String albumId, {
  ComicDetail? initialDetail,
}) {
  return Navigator.of(context, rootNavigator: true).push(
    CupertinoPageRoute(
      builder: (_) => AlbumDetailScreen(albumId: albumId, initialDetail: initialDetail),
    ),
  );
}

Future<void> openReaderScreen(
  BuildContext context, {
  required String albumId,
  required String photoId,
  required String title,
  String source = 'online',
  String coverUrl = '',
  int initialPage = 0,
  List<ComicEpisode> episodes = const [],
}) {
  return Navigator.of(context, rootNavigator: true).push(
    CupertinoPageRoute(
      builder: (_) => ReaderScreen(
        albumId: albumId,
        photoId: photoId,
        title: title,
        source: source,
        coverUrl: coverUrl,
        initialPage: initialPage,
        initialEpisodes: episodes,
      ),
    ),
  );
}

class JmlisColors {
  static bool isDark(BuildContext context) => LiquidTokens.isDark(context);
  static Color canvas(BuildContext context) => LiquidTokens.canvas(context);
  static Color card(BuildContext context) => LiquidTokens.solid(context);
  static Color elevated(BuildContext context) => LiquidTokens.elevated(context);
  static Color border(BuildContext context) => LiquidTokens.separator(context);
  static Color accent(BuildContext context) => LiquidTokens.accentStrong(context);
  static Color accentSoft(BuildContext context) => LiquidTokens.accentSoft(context);
  static Color secondaryText(BuildContext context) => LiquidTokens.muted(context);
}

class ModernCoverImage extends ConsumerStatefulWidget {
  final String coverUrl;
  final String? localPath;
  final List<String> fallbacks;
  final Map<String, String> headers;
  final double borderRadius;
  final double? width;
  final double? height;
  final BoxFit fit;
  final bool allowPreview;
  final bool tapToPreview;

  const ModernCoverImage({
    super.key,
    required this.coverUrl,
    this.localPath,
    this.fallbacks = const [],
    this.headers = const {},
    this.borderRadius = 16,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.allowPreview = true,
    this.tapToPreview = false,
  });

  @override
  ConsumerState<ModernCoverImage> createState() => _ModernCoverImageState();
}

class _ModernCoverImageState extends ConsumerState<ModernCoverImage> {
  int _urlIndex = 0;
  bool _tempReveal = false;
  CoverPrivacyMode? _lastPrivacy;

  @override
  void didUpdateWidget(covariant ModernCoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coverUrl != widget.coverUrl || oldWidget.localPath != widget.localPath) {
      _urlIndex = 0;
      _tempReveal = false;
    }
  }

  static bool _isHttpUrl(String u) => u.startsWith('http://') || u.startsWith('https://');

  List<String> get _candidates => [
        if (_isHttpUrl(widget.coverUrl)) widget.coverUrl,
        ...widget.fallbacks.where(_isHttpUrl),
      ];

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final privacy = ref.watch(hybridControllerProvider.select((s) => s.settings.coverPrivacyMode));
    if (_lastPrivacy != null && _lastPrivacy != privacy && _tempReveal) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _tempReveal = false);
      });
    }
    _lastPrivacy = privacy;

    if (privacy == CoverPrivacyMode.hide) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        child: Container(
          width: widget.width,
          height: widget.height,
          color: LiquidTokens.elevated(context),
          alignment: Alignment.center,
          child: Icon(
            CupertinoIcons.eye_slash,
            size: 24,
            color: LiquidTokens.muted(context),
          ),
        ),
      );
    }

    final localFilePath = widget.localPath != null && widget.localPath!.isNotEmpty
        ? widget.localPath!
        : (widget.coverUrl.startsWith('file://') ? widget.coverUrl.substring(7) : null);
    final hasLocalFile = localFilePath != null && File(localFilePath).existsSync();
    final urls = _candidates;
    final hasImage = hasLocalFile || _urlIndex < urls.length;
    final isBlurred = privacy == CoverPrivacyMode.blur && !_tempReveal && hasImage;
    final showPreviewToggle = widget.allowPreview &&
        (widget.width == null || widget.width! >= 72) &&
        privacy == CoverPrivacyMode.blur &&
        hasImage;

    Widget fallbackBox(BuildContext ctx) => Container(
          width: widget.width,
          height: widget.height,
          color: LiquidTokens.elevated(ctx),
          alignment: Alignment.center,
          child: Icon(
            CupertinoIcons.book,
            size: 24,
            color: LiquidTokens.muted(ctx),
          ),
        );

    Widget buildNetworkChild() => Image.network(
          urls[_urlIndex],
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          cacheWidth: (widget.width != null && widget.width!.isFinite)
              ? (widget.width! * 2.5).round().clamp(160, 600)
              : 480,
          headers: widget.headers.isEmpty ? null : widget.headers,
          loadingBuilder: (ctx, imgChild, progress) {
            if (progress == null) return imgChild;
            return Container(
              width: widget.width,
              height: widget.height,
              color: LiquidTokens.elevated(ctx),
              alignment: Alignment.center,
              child: const CupertinoActivityIndicator(radius: 10),
            );
          },
          errorBuilder: (ctx, _, __) {
            if (_urlIndex + 1 < urls.length) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) setState(() => _urlIndex++);
              });
            }
            return fallbackBox(ctx);
          },
        );

    Widget child = !hasImage
        ? Container(
            width: widget.width,
            height: widget.height,
            color: LiquidTokens.elevated(context),
            alignment: Alignment.center,
            child: Icon(
              CupertinoIcons.book_fill,
              size: 26,
              color: LiquidTokens.muted(context),
            ),
          )
        : hasLocalFile
            ? Image.file(
                File(localFilePath),
                width: widget.width,
                height: widget.height,
                fit: widget.fit,
                cacheWidth: (widget.width != null && widget.width!.isFinite)
              ? (widget.width! * 2.5).round().clamp(160, 600)
              : 480,
                gaplessPlayback: true,
                frameBuilder: (ctx, imgChild, frame, wasSynchronouslyLoaded) {
                  if (wasSynchronouslyLoaded || frame != null) return imgChild;
                  return Container(
                    width: widget.width,
                    height: widget.height,
                    color: LiquidTokens.elevated(ctx),
                    alignment: Alignment.center,
                    child: const CupertinoActivityIndicator(radius: 10),
                  );
                },
                errorBuilder: (ctx, _, __) => _urlIndex < urls.length ? buildNetworkChild() : fallbackBox(ctx),
              )
            : buildNetworkChild();

    if (isBlurred) {
      child = ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: child,
      );
    }

    if (showPreviewToggle) {
      child = Stack(
        fit: StackFit.passthrough,
        children: [
          if (widget.tapToPreview)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _tempReveal = !_tempReveal),
              child: child,
            )
          else
            child,
          Positioned(
            right: 7,
            bottom: 8,
            child: Semantics(
              button: true,
              label: isBlurred ? i18n.s.previewCover : i18n.s.blurCover,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _tempReveal = !_tempReveal),
                child: Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F1920).withValues(alpha: 0.62),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: CupertinoColors.white.withValues(alpha: 0.36),
                      width: 0.7,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    isBlurred ? CupertinoIcons.eye : CupertinoIcons.eye_slash,
                    size: 14,
                    color: CupertinoColors.white,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: child,
    );
  }
}

class ComicGridMetrics {
  final int crossAxisCount;
  final double mainAxisSpacing;
  final double crossAxisSpacing;
  final double childAspectRatio;

  const ComicGridMetrics({
    required this.crossAxisCount,
    required this.mainAxisSpacing,
    required this.crossAxisSpacing,
    required this.childAspectRatio,
  });
}

/// Resolves grid column count from viewport width and user setting (`0` = auto).
int resolveComicGridColumnsForWidth(double width, int gridColumns) {
  if (gridColumns == 2 || gridColumns == 3 || gridColumns == 4) {
    return gridColumns;
  }
  return width >= 680 ? 3 : 2;
}

/// Resolves grid column count using [MediaQuery.sizeOf].
int resolveComicGridColumns(BuildContext context, int gridColumns) {
  return resolveComicGridColumnsForWidth(MediaQuery.sizeOf(context).width, gridColumns);
}

/// Returns spacing and aspect ratio tuned per column density to avoid text/cover crowding.
ComicGridMetrics resolveComicGridMetrics(int crossCount) {
  if (crossCount >= 4) {
    return const ComicGridMetrics(
      crossAxisCount: 4,
      mainAxisSpacing: 10,
      crossAxisSpacing: 8,
      childAspectRatio: 0.52,
    );
  }
  if (crossCount == 3) {
    return const ComicGridMetrics(
      crossAxisCount: 3,
      mainAxisSpacing: 12,
      crossAxisSpacing: 10,
      childAspectRatio: 0.56,
    );
  }
  return const ComicGridMetrics(
    crossAxisCount: 2,
    mainAxisSpacing: 14,
    crossAxisSpacing: 12,
    childAspectRatio: 0.60,
  );
}

/// Solid Reading Card with Clear Glass cover chips.
class ModernComicCard extends ConsumerWidget {
  final ComicSummary album;
  final String? localCoverPath;
  final int? rank;
  final String? badge;
  final VoidCallback onTap;

  const ModernComicCard({
    super.key,
    required this.album,
    this.localCoverPath,
    this.rank,
    this.badge,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final i18n = ref.watch(appI18nProvider);
    final gridSetting = ref.watch(hybridControllerProvider.select((s) => s.settings.gridColumns));
    final privacy = ref.watch(hybridControllerProvider.select((s) => s.settings.coverPrivacyMode));
    final resolvedColumns = resolveComicGridColumns(context, gridSetting);
    final categoryLabel = i18n.td(album.category.trim());
    return LayoutBuilder(
      builder: (context, constraints) {
        final cardWidth = constraints.maxWidth.isFinite ? constraints.maxWidth : 150.0;
        final isCompact = cardWidth < 125;
        final isUltraCompact = cardWidth < 96;
        final outerRadius = isUltraCompact ? 14.0 : (isCompact ? 17.0 : 22.0);
        final innerRadius = isUltraCompact ? 10.0 : (isCompact ? 12.0 : 15.0);
        final cardPadding = isUltraCompact ? 4.5 : (isCompact ? 6.0 : 8.0);
        final textPadH = isUltraCompact ? 2.0 : (isCompact ? 3.0 : 4.0);
        final titleSize = isUltraCompact ? 10.5 : (isCompact ? 11.5 : 13.5);
        final authorSize = isUltraCompact ? 9.5 : (isCompact ? 10.0 : 11.5);
        final showSecondaryChips = !isCompact;
        final hideRankBadge = resolvedColumns >= 3 || isCompact;
        final chipInset = isUltraCompact ? 4.0 : (isCompact ? 5.0 : 7.0);

        return LiquidSpringControl(
          onTap: onTap,
          child: LiquidSolidCard(
            borderRadius: outerRadius,
            padding: EdgeInsets.all(cardPadding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ModernCoverImage(
                        coverUrl: album.coverUrl,
                        localPath: localCoverPath,
                        fallbacks: album.coverFallbacks,
                        headers: album.coverHeaders,
                        borderRadius: innerRadius,
                      ),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: isCompact ? 28 : 44,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.vertical(bottom: Radius.circular(innerRadius)),
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  const Color(0x000F1920),
                                  const Color(0xFF0F1920).withValues(alpha: isCompact ? 0.35 : 0.62),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (rank != null && !hideRankBadge)
                        Positioned(
                          top: chipInset,
                          left: chipInset,
                          child: Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: isUltraCompact ? 5 : (isCompact ? 6 : 8),
                              vertical: isCompact ? 2 : 3,
                            ),
                            decoration: BoxDecoration(
                              color: rank == 1
                                  ? const Color(0xFFB5751C)
                                  : rank == 2
                                      ? const Color(0xFF4C5D57)
                                      : rank == 3
                                          ? const Color(0xFF8C5824)
                                          : const Color(0xFF0F1920).withValues(alpha: 0.66),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: CupertinoColors.white.withValues(alpha: 0.36),
                                width: 0.8,
                              ),
                            ),
                            child: Text(
                              '#$rank',
                              style: TextStyle(
                                fontSize: isUltraCompact ? 9 : (isCompact ? 9.5 : 10.5),
                                fontWeight: FontWeight.w700,
                                color: CupertinoColors.white,
                              ),
                            ),
                          ),
                        ),
                      if (badge != null && badge!.isNotEmpty)
                        Positioned(
                          top: chipInset,
                          right: chipInset,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: isUltraCompact ? 46 : (isCompact ? 64 : 96)),
                            child: LiquidGlassSurface(
                              variant: LiquidGlassVariant.clear,
                              onDarkScene: true,
                              borderRadius: 999,
                              blurSigma: 8,
                              padding: EdgeInsets.symmetric(
                                horizontal: isUltraCompact ? 5 : (isCompact ? 6 : 8),
                                vertical: isCompact ? 2 : 3,
                              ),
                              child: Text(
                                badge!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: isUltraCompact ? 8.5 : (isCompact ? 9 : 10),
                                  fontWeight: FontWeight.w600,
                                  color: CupertinoColors.white,
                                ),
                              ),
                            ),
                          ),
                        )
                      else if (categoryLabel.isNotEmpty)
                        Positioned(
                          top: chipInset,
                          right: chipInset,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: isUltraCompact ? 50 : (isCompact ? 68 : 82)),
                            child: LiquidGlassSurface(
                              variant: LiquidGlassVariant.clear,
                              onDarkScene: true,
                              borderRadius: 999,
                              blurSigma: isCompact ? 8 : 10,
                              child: Container(
                                padding: EdgeInsets.symmetric(
                                  horizontal: isUltraCompact ? 5 : (isCompact ? 6 : 8),
                                  vertical: isCompact ? 2 : 3,
                                ),
                                color: LiquidTokens.lightSceneDeep.withValues(alpha: 0.30),
                                child: Text(
                                  categoryLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: isUltraCompact ? 8.5 : (isCompact ? 9 : 10),
                                    fontWeight: FontWeight.w600,
                                    height: 1.15,
                                    color: CupertinoColors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (showSecondaryChips)
                        Positioned(
                          left: 7,
                          right: privacy == CoverPrivacyMode.blur ? 40 : 7,
                          bottom: 7,
                          child: IgnorePointer(
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.start,
                              children: [
                                Flexible(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF0F1920).withValues(alpha: 0.52),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: CupertinoColors.white.withValues(alpha: 0.25),
                                        width: 0.6,
                                      ),
                                    ),
                                    child: Text(
                                      'JM${album.albumId}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w600,
                                        color: CupertinoColors.white,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                SizedBox(height: isUltraCompact ? 4 : (isCompact ? 6 : 8)),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: textPadH),
                  child: Text(
                    album.title.isEmpty ? 'JM${album.albumId}' : i18n.td(album.title),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: titleSize,
                      fontWeight: FontWeight.w600,
                      height: isCompact ? 1.2 : 1.25,
                      color: LiquidTokens.ink(context),
                    ),
                  ),
                ),
                SizedBox(height: isCompact ? 2 : 3),
                Padding(
                  padding: EdgeInsets.fromLTRB(textPadH, 0, textPadH, isCompact ? 1 : 2),
                  child: Text(
                    album.author.isNotEmpty
                        ? i18n.td(album.author)
                        : (album.tags.isNotEmpty
                            ? album.tags.take(2).map((t) => '#${i18n.td(t)}').join(' ')
                            : (categoryLabel.isNotEmpty ? categoryLabel : i18n.s.featuredComic)),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: authorSize, color: LiquidTokens.muted(context)),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class SkeletonGridSliver extends ConsumerWidget {
  final int count;
  final int? crossCount;
  const SkeletonGridSliver({super.key, this.count = 6, this.crossCount});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final gridSetting = ref.watch(hybridControllerProvider.select((s) => s.settings.gridColumns));
    final resolvedCount = crossCount ?? resolveComicGridColumns(context, gridSetting);
    final metrics = resolveComicGridMetrics(resolvedCount);
    final isCompact = resolvedCount >= 3;
    final outerRadius = resolvedCount >= 4 ? 14.0 : (isCompact ? 17.0 : 22.0);
    final innerRadius = resolvedCount >= 4 ? 10.0 : (isCompact ? 12.0 : 15.0);
    final pad = resolvedCount >= 4 ? 4.5 : (isCompact ? 6.0 : 8.0);
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: metrics.crossAxisCount,
          mainAxisSpacing: metrics.mainAxisSpacing,
          crossAxisSpacing: metrics.crossAxisSpacing,
          childAspectRatio: metrics.childAspectRatio,
        ),
        delegate: SliverChildBuilderDelegate(
          (ctx, _) => LiquidSolidCard(
            borderRadius: outerRadius,
            padding: EdgeInsets.all(pad),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: LiquidTokens.elevated(ctx),
                      borderRadius: BorderRadius.circular(innerRadius),
                    ),
                  ),
                ),
                SizedBox(height: isCompact ? 6 : 10),
                Container(
                  height: isCompact ? 10 : 12,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: LiquidTokens.elevated(ctx),
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  height: isCompact ? 8 : 10,
                  width: isCompact ? 48 : 72,
                  decoration: BoxDecoration(
                    color: LiquidTokens.elevated(ctx),
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
              ],
            ),
          ),
          childCount: count,
        ),
      ),
    );
  }
}

class CommentCardTile extends ConsumerWidget {
  final CommentItemModel comment;
  final VoidCallback? onReply;
  final VoidCallback? onOpenAlbum;
  const CommentCardTile({
    super.key,
    required this.comment,
    this.onReply,
    this.onOpenAlbum,
  });

  static const _avatarPalette = [
    Color(0xFF25414A),
    Color(0xFF355B63),
    Color(0xFF557B79),
    Color(0xFF3E6B66),
    Color(0xFF4A5E6D),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final i18n = ref.watch(appI18nProvider);
    final c = comment;
    final name = c.username.isEmpty ? i18n.s.anonymousReader : i18n.td(c.username);
    final avatarColor = _avatarPalette[name.hashCode.abs() % _avatarPalette.length];

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      child: LiquidSolidCard(
        borderRadius: 22,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(color: avatarColor, shape: BoxShape.circle),
                  alignment: Alignment.center,
                  child: Text(
                    name.substring(0, 1).toUpperCase(),
                    style: const TextStyle(color: CupertinoColors.white, fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                            ),
                          ),
                          if (c.levelName.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: LiquidTokens.accentSoft(context),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                i18n.td(c.levelName),
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  color: LiquidTokens.accentStrong(context),
                                ),
                              ),
                            ),
                          ],
                          if (c.spoiler) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0xFFB5751C).withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                i18n.s.spoiler,
                                style: const TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFFB5751C),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (c.addtime.isNotEmpty)
                        Text(
                          c.addtime,
                          style: TextStyle(fontSize: 11, color: LiquidTokens.muted(context)),
                        ),
                    ],
                  ),
                ),
                if ((int.tryParse(c.likes) ?? 0) > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: LiquidTokens.elevated(context),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(CupertinoIcons.hand_thumbsup_fill, size: 11, color: LiquidTokens.muted(context)),
                        const SizedBox(width: 4),
                        Text(c.likes, style: TextStyle(fontSize: 11, color: LiquidTokens.muted(context))),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              c.content.isEmpty ? i18n.s.emptyComment : i18n.td(c.content),
              style: const TextStyle(fontSize: 14, height: 1.5),
            ),
            if (c.replies.isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: LiquidTokens.elevated(context),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: c.replies
                      .map(
                        (r) => Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: '${r.username.isEmpty ? i18n.s.anonymous : i18n.td(r.username)}：',
                                  style: TextStyle(fontWeight: FontWeight.w600, color: LiquidTokens.accentStrong(context)),
                                ),
                                TextSpan(text: i18n.td(r.content)),
                              ],
                            ),
                            style: const TextStyle(fontSize: 12.5, height: 1.45),
                          ),
                        ),
                      )
                      .toList(),
                ),
              ),
            ],
            if (onReply != null || (onOpenAlbum != null && c.albumId.isNotEmpty)) ...[
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (onOpenAlbum != null && c.albumId.isNotEmpty)
                    GestureDetector(
                      onTap: onOpenAlbum,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                        decoration: BoxDecoration(
                          color: LiquidTokens.accentSoft(context),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          i18n.fmt(i18n.s.viewAlbumTpl, {'id': c.albumId}),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: LiquidTokens.accentStrong(context),
                          ),
                        ),
                      ),
                    ),
                  if (onOpenAlbum != null && c.albumId.isNotEmpty && onReply != null)
                    const SizedBox(width: 8),
                  if (onReply != null)
                    GestureDetector(
                      onTap: onReply,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                        decoration: BoxDecoration(
                          color: LiquidTokens.elevated(context),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(CupertinoIcons.reply, size: 12, color: LiquidTokens.muted(context)),
                            const SizedBox(width: 4),
                            Text(
                              i18n.s.reply,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: LiquidTokens.muted(context),
                              ),
                            ),
                          ],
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
  }
}

Future<bool> showAccountLoginSheet(BuildContext context, WidgetRef ref) async {
  final result = await showCupertinoModalPopup<bool>(
    context: context,
    builder: (ctx) => _AccountLoginSheet(ref: ref),
  );
  return result == true;
}

class _AccountLoginSheet extends ConsumerStatefulWidget {
  final WidgetRef ref;
  const _AccountLoginSheet({required this.ref});

  @override
  ConsumerState<_AccountLoginSheet> createState() => _AccountLoginSheetState();
}

class _AccountLoginSheetState extends ConsumerState<_AccountLoginSheet> {
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  bool _submitting = false;
  bool _obscurePassword = true;
  bool _rememberCredentials = true;
  bool _userEditedFields = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadRememberedCredentials();
  }

  Future<void> _loadRememberedCredentials() async {
    final saved = await widget.ref
        .read(hybridControllerProvider.notifier)
        .loadRememberedLoginCredentials();
    if (!mounted) return;
    setState(() {
      _rememberCredentials = saved.remember;
      if (!_userEditedFields && saved.remember) {
        if (saved.username.isNotEmpty) {
          _userCtrl.text = saved.username;
        }
        if (saved.password.isNotEmpty) {
          _passCtrl.text = saved.password;
        }
      }
    });
  }

  @override
  void dispose() {
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final u = _userCtrl.text.trim();
    final p = _passCtrl.text;
    if (u.isEmpty || p.isEmpty) {
      setState(() => _error = ref.read(appI18nProvider).s.enterCredentials);
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.ref.read(hybridControllerProvider.notifier).login(
            u,
            p,
            rememberCredentials: _rememberCredentials,
          );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _error = '$e'.replaceFirst('Exception: ', '');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final mode = widget.ref.read(hybridControllerProvider).activeMode;
    final modeLabel = mode == ActiveMode.lanServer ? i18n.s.loginChannelLan : i18n.s.loginChannelDirect;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
        child: LiquidGlassSurface(
          variant: LiquidGlassVariant.tinted,
          borderRadius: LiquidTokens.radiusSheet,
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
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
                const SizedBox(height: 16),
                Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Image.asset('assets/icon/app_icon.png', width: 40, height: 40),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(i18n.s.loginSheetTitle, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                          Text(
                            i18n.fmt(i18n.s.loginChannelTpl, {'channel': modeLabel}),
                            style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                CupertinoTextField(
                  controller: _userCtrl,
                  placeholder: i18n.s.usernameOrEmail,
                  onChanged: (_) => _userEditedFields = true,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                  decoration: BoxDecoration(
                    color: LiquidTokens.solid(context),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: LiquidTokens.separator(context)),
                  ),
                ),
                const SizedBox(height: 10),
                CupertinoTextField(
                  controller: _passCtrl,
                  placeholder: i18n.s.password,
                  obscureText: _obscurePassword,
                  onChanged: (_) => _userEditedFields = true,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                  suffix: CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    minimumSize: const Size(32, 32),
                    onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                    child: Icon(
                      _obscurePassword ? CupertinoIcons.eye_slash : CupertinoIcons.eye,
                      size: 18,
                      color: LiquidTokens.muted(context),
                    ),
                  ),
                  decoration: BoxDecoration(
                    color: LiquidTokens.solid(context),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: LiquidTokens.separator(context)),
                  ),
                  onSubmitted: (_) => _submit(),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            i18n.s.rememberCredentials,
                            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            i18n.s.rememberCredentialsHint,
                            style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(context)),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    CupertinoSwitch(
                      activeTrackColor: LiquidTokens.accent(context),
                      value: _rememberCredentials,
                      onChanged: _submitting
                          ? null
                          : (val) async {
                              setState(() => _rememberCredentials = val);
                              await widget.ref
                                  .read(hybridControllerProvider.notifier)
                                  .setRememberLoginCredentials(val);
                            },
                    ),
                  ],
                ),
                if (_error != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _error!,
                    style: const TextStyle(color: CupertinoColors.systemRed, fontSize: 12.5),
                  ),
                ],
                const SizedBox(height: 18),
                LiquidSpringControl(
                  onTap: _submitting ? null : _submit,
                  child: Container(
                    height: 48,
                    decoration: BoxDecoration(
                      color: LiquidTokens.scene(context),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    alignment: Alignment.center,
                    child: _submitting
                        ? const CupertinoActivityIndicator(color: CupertinoColors.white)
                        : Text(
                            i18n.s.login,
                            style: const TextStyle(color: CupertinoColors.white, fontWeight: FontWeight.w600, fontSize: 15),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class LiquidPaginationBar extends ConsumerStatefulWidget {
  final int page;
  final int? pageCount;
  final bool hasNext;
  final ValueChanged<int> onPageChange;

  const LiquidPaginationBar({
    super.key,
    required this.page,
    this.pageCount,
    this.hasNext = true,
    required this.onPageChange,
  });

  @override
  ConsumerState<LiquidPaginationBar> createState() => _LiquidPaginationBarState();
}

class _LiquidPaginationBarState extends ConsumerState<LiquidPaginationBar> {
  late final TextEditingController _jumpCtrl;

  @override
  void initState() {
    super.initState();
    _jumpCtrl = TextEditingController(text: '${widget.page}');
  }

  @override
  void didUpdateWidget(covariant LiquidPaginationBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.page != widget.page) {
      _jumpCtrl.text = '${widget.page}';
    }
  }

  @override
  void dispose() {
    _jumpCtrl.dispose();
    super.dispose();
  }

  void _submitJump() {
    final parsed = int.tryParse(_jumpCtrl.text.trim());
    if (parsed == null || parsed < 1) {
      _jumpCtrl.text = '${widget.page}';
      return;
    }
    final maxPage = widget.pageCount;
    final target = (maxPage != null && maxPage > 0) ? parsed.clamp(1, maxPage) : parsed;
    _jumpCtrl.text = '$target';
    FocusScope.of(context).unfocus();
    if (target != widget.page) {
      widget.onPageChange(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final maxPage = widget.pageCount;
    final canPrev = widget.page > 1;
    final canNext = (maxPage != null && maxPage > 0) ? widget.page < maxPage : widget.hasNext;
    final pageText = (maxPage != null && maxPage > 0)
        ? '${widget.page} / $maxPage'
        : i18n.fmt(i18n.s.pageNumberTpl, {'page': widget.page});

    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                onPressed: canPrev ? () => widget.onPageChange(widget.page - 1) : null,
                child: Text(i18n.s.prevPage),
              ),
              Text(
                pageText,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: LiquidTokens.ink(context),
                ),
              ),
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                onPressed: canNext ? () => widget.onPageChange(widget.page + 1) : null,
                child: Text(i18n.s.nextPage),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                width: 68,
                height: 34,
                child: CupertinoTextField(
                  controller: _jumpCtrl,
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.go,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: LiquidTokens.ink(context)),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: LiquidTokens.solid(context),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: LiquidTokens.separator(context)),
                  ),
                  onSubmitted: (_) => _submitJump(),
                ),
              ),
              const SizedBox(width: 8),
              LiquidSpringControl(
                onTap: _submitJump,
                child: Container(
                  height: 34,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: LiquidTokens.accentSoft(context),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    i18n.s.jump,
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
    );
  }
}

/// Shared modal picker for toggling/creating/managing local shelves for an album.
Future<List<String>?> showLocalShelfPickerSheet({
  required BuildContext context,
  required WidgetRef ref,
  required String albumId,
  required String title,
  String author = '',
  String coverUrl = '',
  List<String> tags = const [],
  ValueChanged<List<String>>? onShelfIdsChanged,
}) async {
  final i18n = ref.read(appI18nProvider);
  final ctrl = ref.read(hybridControllerProvider.notifier);
  try {
    final results = await Future.wait([
      ctrl.listShelves(),
      ctrl.listAlbumShelves(albumId),
    ]);
    var shelves = results[0] as List<LocalShelfModel>;
    var joined = (results[1] as List<String>).toSet();
    onShelfIdsChanged?.call(joined.toList());
    if (!context.mounted) return joined.toList();

    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          Future<void> createAndAdd() async {
            final textCtrl = TextEditingController();
            final name = await showCupertinoDialog<String>(
              context: ctx,
              builder: (dctx) => CupertinoAlertDialog(
                title: Text(i18n.s.newShelfTitle),
                content: Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: CupertinoTextField(controller: textCtrl, placeholder: i18n.s.enterShelfName),
                ),
                actions: [
                  CupertinoDialogAction(child: Text(i18n.s.cancel), onPressed: () => Navigator.pop(dctx)),
                  CupertinoDialogAction(
                    isDefaultAction: true,
                    onPressed: () => Navigator.pop(dctx, textCtrl.text.trim()),
                    child: Text(i18n.s.createAndJoin),
                  ),
                ],
              ),
            );
            textCtrl.dispose();
            if (name == null || name.isEmpty) return;
            final created = await ctrl.saveShelf(name);
            await ctrl.addShelfItem(
              created.shelfId,
              albumId: albumId,
              title: title,
              author: author,
              coverUrl: coverUrl,
              tags: tags,
            );
            shelves = await ctrl.listShelves();
            joined.add(created.shelfId);
            onShelfIdsChanged?.call(joined.toList());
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
                    child: Text(i18n.s.renameFolder),
                  ),
                  CupertinoActionSheetAction(
                    isDestructiveAction: true,
                    onPressed: () => Navigator.pop(actx, 'delete'),
                    child: Text(i18n.s.deleteFolder),
                  ),
                ],
                cancelButton: CupertinoActionSheetAction(
                  onPressed: () => Navigator.pop(actx),
                  child: Text(i18n.s.cancel),
                ),
              ),
            );
            if (action == 'rename' && ctx.mounted) {
              final textCtrl = TextEditingController(text: s.name);
              final nextName = await showCupertinoDialog<String>(
                context: ctx,
                builder: (dctx) => CupertinoAlertDialog(
                  title: Text(i18n.s.renameShelfTitle),
                  content: Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: CupertinoTextField(controller: textCtrl, placeholder: i18n.s.enterNewName),
                  ),
                  actions: [
                    CupertinoDialogAction(child: Text(i18n.s.cancel), onPressed: () => Navigator.pop(dctx)),
                    CupertinoDialogAction(
                      isDefaultAction: true,
                      onPressed: () => Navigator.pop(dctx, textCtrl.text.trim()),
                      child: Text(i18n.s.save),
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
              onShelfIdsChanged?.call(joined.toList());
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
                          Text(
                            i18n.s.addToLocalShelf,
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                          ),
                          CupertinoButton(
                            padding: EdgeInsets.zero,
                            onPressed: createAndAdd,
                            child: Text(i18n.s.newPlus),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Expanded(
                        child: shelves.isEmpty
                            ? Center(
                                child: Text(
                                  i18n.s.noShelvesHint,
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
                                      subtitle: Text(i18n.fmt(i18n.s.worksCountTpl, {'count': s.itemCount})),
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
                                          await ctrl.removeShelfItem(s.shelfId, albumId);
                                          joined.remove(s.shelfId);
                                        } else {
                                          await ctrl.addShelfItem(
                                            s.shelfId,
                                            albumId: albumId,
                                            title: title,
                                            author: author,
                                            coverUrl: coverUrl,
                                            tags: tags,
                                          );
                                          joined.add(s.shelfId);
                                        }
                                        onShelfIdsChanged?.call(joined.toList());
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
    return joined.toList();
  } catch (e) {
    if (context.mounted) {
      showCupertinoDialog(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: Text(i18n.s.readShelvesFailed),
          content: Text('$e'.replaceFirst('Exception: ', '')),
          actions: [CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx))],
        ),
      );
    }
    return null;
  }
}
