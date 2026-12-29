import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../core/storage/media_disk_cache.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../detail/album_detail_screen.dart';
import '../reader/reader_screen.dart';
import '../theme/liquid_glass_theme.dart';
import 'desktop_ui.dart';
import 'liquid_glass.dart';

class HiddenCoverView extends StatelessWidget {
  final String customCoverPath;
  final double? width;
  final double? height;
  final double borderRadius;
  final BoxFit fit;

  const HiddenCoverView({
    super.key,
    required this.customCoverPath,
    this.width,
    this.height,
    this.borderRadius = 14,
    this.fit = BoxFit.cover,
  });

  @override
  Widget build(BuildContext context) {
    final cleanPath = customCoverPath.trim();
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: SizedBox(
        width: width,
        height: height,
        child: cleanPath.isNotEmpty
            ? Image.file(
                File(cleanPath),
                width: width,
                height: height,
                fit: fit,
                cacheWidth: isDesktopPlatform ? 320 : 420,
                gaplessPlayback: true,
                errorBuilder: (_, __, ___) => _DefaultHiddenCoverArtwork(
                  borderRadius: borderRadius,
                ),
              )
            : _DefaultHiddenCoverArtwork(
                borderRadius: borderRadius,
              ),
      ),
    );
  }
}

class _DefaultHiddenCoverArtwork extends StatelessWidget {
  final double borderRadius;

  const _DefaultHiddenCoverArtwork({
    required this.borderRadius,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    final accentStrong = LiquidTokens.accentStrong(context);
    final gradColors = isDark
        ? const [Color(0xFF1D2C31), Color(0xFF152227), Color(0xFF0F181C)]
        : const [Color(0xFFEAF1EE), Color(0xFFDCE7E3), Color(0xFFCFE0E2)];
    final spineColor = isDark
        ? const Color(0x38050A0D)
        : const Color(0x161E3B3F);
    final creaseColor = isDark
        ? const Color(0x18FFFFFF)
        : const Color(0x66FFFFFF);
    final frameColor = isDark
        ? accentStrong.withValues(alpha: 0.16)
        : const Color(0xFF285559).withValues(alpha: 0.12);
    final outerRingBg = isDark
        ? const Color(0xFF24373D).withValues(alpha: 0.72)
        : const Color(0xFFFFFFFF).withValues(alpha: 0.56);
    final outerRingBorder = isDark
        ? accentStrong.withValues(alpha: 0.22)
        : const Color(0xFF285559).withValues(alpha: 0.13);
    final innerCircleBg = isDark
        ? const Color(0xFF18272D).withValues(alpha: 0.92)
        : const Color(0xFFF6FAF8).withValues(alpha: 0.92);
    final labelColor = isDark
        ? accentStrong.withValues(alpha: 0.62)
        : const Color(0xFF2F585C).withValues(alpha: 0.62);

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: gradColors,
        ),
      ),
      child: LayoutBuilder(
        builder: (ctx, constraints) {
          final maxW = constraints.maxWidth.isFinite ? constraints.maxWidth : 120.0;
          final maxH = constraints.maxHeight.isFinite ? constraints.maxHeight : 160.0;
          final isFull = maxW >= 88 && maxH >= 96;
          final showMonogram = maxH >= 130 && maxW >= 96;
          final spineW = (maxW * 0.065).clamp(4.0, 9.0);
          final minSide = maxW < maxH ? maxW : maxH;
          final medallionSize = isFull
              ? (minSide * 0.38).clamp(38.0, 52.0)
              : (minSide * 0.48).clamp(22.0, 34.0);
          final iconSize = isFull ? (medallionSize * 0.44).clamp(16.0, 22.0) : (medallionSize * 0.5).clamp(11.0, 15.0);
          final insetRadius = (borderRadius - 4).clamp(4.0, 12.0);

          return Stack(
            fit: StackFit.expand,
            children: [
              // Subtle top-right ambient sheen
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0.68, -0.72),
                    radius: 0.95,
                    colors: isDark
                        ? [const Color(0x264D8D86), const Color(0x00000000)]
                        : [const Color(0x5CFFFFFF), const Color(0x00FFFFFF)],
                  ),
                ),
              ),
              // Hardcover left spine strip + crease highlight
              Positioned(
                top: 0,
                bottom: 0,
                left: 0,
                width: spineW,
                child: ColoredBox(color: spineColor),
              ),
              Positioned(
                top: 0,
                bottom: 0,
                left: spineW,
                width: 1,
                child: ColoredBox(color: creaseColor),
              ),
              // Inset hairline bookplate frame for regular cards
              if (isFull)
                Positioned.fill(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(spineW + 7, 8, 8, 8),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(insetRadius),
                        border: Border.all(color: frameColor, width: 0.8),
                      ),
                    ),
                  ),
                ),
              // Centered medallion (+ subtle monogram on full cards)
              Center(
                child: Padding(
                  padding: EdgeInsets.only(left: spineW * 0.45),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: medallionSize,
                        height: medallionSize,
                        decoration: BoxDecoration(
                          color: outerRingBg,
                          shape: BoxShape.circle,
                          border: Border.all(color: outerRingBorder, width: 0.8),
                        ),
                        padding: EdgeInsets.all(isFull ? 4.5 : 3),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: innerCircleBg,
                            shape: BoxShape.circle,
                          ),
                          child: Center(
                            child: Icon(
                              CupertinoIcons.eye_slash,
                              size: iconSize,
                              color: accentStrong.withValues(alpha: isDark ? 0.86 : 0.78),
                            ),
                          ),
                        ),
                      ),
                      if (showMonogram) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: 18,
                          height: 1.1,
                          decoration: BoxDecoration(
                            color: accentStrong.withValues(alpha: isDark ? 0.34 : 0.28),
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'JMLIS',
                          style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 2.2,
                            color: labelColor,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

Future<void> openAlbumDetailScreen(
  BuildContext context,
  String albumId, {
  ComicDetail? initialDetail,
  ComicSummary? initialSummary,
}) {
  return Navigator.of(context, rootNavigator: true).push(
    CupertinoPageRoute(
      builder: (_) => AlbumDetailScreen(
        albumId: albumId,
        initialDetail: initialDetail,
        initialSummary: initialSummary,
      ),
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
  final int? cacheWidthOverride;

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
    this.cacheWidthOverride,
  });

  @override
  ConsumerState<ModernCoverImage> createState() => _ModernCoverImageState();
}

class _ModernCoverImageState extends ConsumerState<ModernCoverImage> {
  static final LinkedHashMap<String, bool> _localExistsCache = LinkedHashMap<String, bool>();
  static const int _maxLocalExistsCache = 1024;

  static bool? _peekLocalExists(String path) => _localExistsCache[path];

  static void _rememberLocalExists(String path, bool exists) {
    _localExistsCache.remove(path);
    if (_localExistsCache.length >= _maxLocalExistsCache) {
      _localExistsCache.remove(_localExistsCache.keys.first);
    }
    _localExistsCache[path] = exists;
  }

  File? _cachedFile;
  bool _fetching = false;
  bool _fetchFailed = false;
  bool _localFileFailed = false;
  bool _hasVerifiedLocalFile = false;
  int _diskDecodeRetryCount = 0;
  int _fetchSeq = 0;
  bool _tempReveal = false;
  CoverPrivacyMode? _lastPrivacy;
  late List<String> _cachedCandidates;
  late String _cachedKey;
  String? _resolvedLocalPath;

  void _rebuildDerivedInputs() {
    _cachedCandidates = <String>[
      if (_isHttpUrl(widget.coverUrl)) widget.coverUrl,
      ...widget.fallbacks.where(_isHttpUrl),
    ];
    _resolvedLocalPath = widget.localPath != null && widget.localPath!.isNotEmpty
        ? widget.localPath!
        : (widget.coverUrl.startsWith('file://') ? widget.coverUrl.substring(7) : null);

    if (_cachedCandidates.isEmpty) {
      _cachedKey = '';
    } else {
      // 保留非 token 查询参数（如 /api/v2/media/asset?url=...），避免不同小说封面或创作者头像碰撞
      final uri = Uri.tryParse(_cachedCandidates.first);
      if (uri != null && uri.path.isNotEmpty) {
        final filtered = Map<String, String>.from(uri.queryParameters)..remove('token');
        if (filtered.isEmpty) {
          _cachedKey = 'cover|${uri.path}';
        } else {
          final keys = filtered.keys.toList()..sort();
          final queryPart = keys.map((k) => '$k=${filtered[k]}').join('&');
          _cachedKey = 'cover|${uri.path}?$queryPart';
        }
      } else {
        _cachedKey = 'cover|${_cachedCandidates.first}';
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _rebuildDerivedInputs();
    _syncDiskCover();
  }

  @override
  void didUpdateWidget(covariant ModernCoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coverUrl != widget.coverUrl ||
        oldWidget.localPath != widget.localPath ||
        !listEquals(oldWidget.fallbacks, widget.fallbacks) ||
        !mapEquals(oldWidget.headers, widget.headers)) {
      _fetchSeq++;
      _fetching = false;
      _tempReveal = false;
      _fetchFailed = false;
      _localFileFailed = false;
      _hasVerifiedLocalFile = false;
      _diskDecodeRetryCount = 0;
      _cachedFile = null;
      _rebuildDerivedInputs();
      _syncDiskCover();
    }
  }

  void _syncDiskCover({bool ignoreLocal = false}) {
    if (ref.read(hybridControllerProvider).settings.coverPrivacyMode == CoverPrivacyMode.hide) {
      return;
    }
    if (!ignoreLocal && !_localFileFailed) {
      final localFilePath = _resolvedLocalPath;
      if (localFilePath != null && localFilePath.isNotEmpty) {
        final known = _peekLocalExists(localFilePath);
        if (known == true) {
          _hasVerifiedLocalFile = true;
          return;
        }
        if (known == null) {
          final seq = ++_fetchSeq;
          unawaited(
            File(localFilePath).exists().then((exists) {
              if (exists) {
                _rememberLocalExists(localFilePath, true);
              } else {
                _localExistsCache.remove(localFilePath);
              }
              if (!mounted || seq != _fetchSeq) return;
              if (exists) {
                setState(() => _hasVerifiedLocalFile = true);
              } else {
                _syncDiskCover(ignoreLocal: true);
              }
            }).catchError((_) {
              if (!mounted || seq != _fetchSeq) return;
              _syncDiskCover(ignoreLocal: true);
            }),
          );
          return;
        }
      }
    }
    final key = _cachedKey;
    final urls = _cachedCandidates;
    if (key.isEmpty || urls.isEmpty) return;

    final syncHit = MediaDiskCache.instance.peekFileSync(MediaDiskCache.bucketCovers, key);
    if (syncHit != null) {
      _cachedFile = syncHit;
      return;
    }

    if (_fetching) return;
    final seq = ++_fetchSeq;
    _fetching = true;
    unawaited(
      MediaDiskCache.instance
          .fetchAndCache(
        bucketName: MediaDiskCache.bucketCovers,
        key: key,
        urls: urls,
        headers: widget.headers,
      )
          .then((file) {
        if (!mounted || seq != _fetchSeq) return;
        setState(() {
          _fetching = false;
          _cachedFile = file;
          _fetchFailed = file == null;
        });
      }).catchError((_) {
        if (!mounted || seq != _fetchSeq) return;
        setState(() {
          _fetching = false;
          _fetchFailed = true;
        });
      }),
    );
  }

  static bool _isHttpUrl(String u) => u.startsWith('http://') || u.startsWith('https://');

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final privacy = ref.watch(hybridControllerProvider.select((s) => s.settings.coverPrivacyMode));
    final customHiddenCoverPath = ref.watch(
      hybridControllerProvider.select((s) => s.settings.customHiddenCoverPath),
    );
    if (_lastPrivacy == CoverPrivacyMode.hide && privacy != CoverPrivacyMode.hide) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncDiskCover();
      });
    }
    if (_lastPrivacy != null && _lastPrivacy != privacy && _tempReveal) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _tempReveal = false);
      });
    }
    _lastPrivacy = privacy;

    if (privacy == CoverPrivacyMode.hide) {
      return HiddenCoverView(
        customCoverPath: customHiddenCoverPath,
        width: widget.width,
        height: widget.height,
        borderRadius: widget.borderRadius,
        fit: widget.fit,
      );
    }

    final localFilePath = _resolvedLocalPath;
    final hasLocalFile = localFilePath != null && _hasVerifiedLocalFile;
    final useLocalFile = hasLocalFile && !_localFileFailed;
    final urls = _cachedCandidates;
    final hasImage = useLocalFile || (localFilePath != null && !_localFileFailed && _peekLocalExists(localFilePath) == null) || urls.isNotEmpty;
    final isBlurred = privacy == CoverPrivacyMode.blur && !_tempReveal && hasImage;
    final showPreviewToggle = widget.allowPreview &&
        (widget.width == null || widget.width! >= 72) &&
        privacy == CoverPrivacyMode.blur &&
        hasImage;
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 2.5);
    final baseCacheWidth = widget.cacheWidthOverride ??
        ((widget.width != null && widget.width!.isFinite)
            ? (widget.width! * dpr).round().clamp(120, 480)
            : (isDesktopPlatform ? 320 : 420));
    // Privacy blur needs only a 64px thumbnail with sigma=6, cutting GPU fill cost >10x.
    final resolvedCacheWidth = isBlurred ? 64 : baseCacheWidth;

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

    Widget buildDiskOrLoadingChild() {
      final cached = _cachedFile ??
          (_cachedKey.isNotEmpty
              ? MediaDiskCache.instance.peekFileSync(MediaDiskCache.bucketCovers, _cachedKey)
              : null);
      if (cached != null) {
        return Image.file(
          cached,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          cacheWidth: resolvedCacheWidth,
          gaplessPlayback: true,
          errorBuilder: (ctx, _, __) {
            final staleKey = _cachedKey;
            final staleFile = cached;
            final seq = _fetchSeq;
            if (!_fetching && !_fetchFailed) {
              if (_diskDecodeRetryCount < 1 && staleKey.isNotEmpty) {
                _diskDecodeRetryCount++;
                WidgetsBinding.instance.addPostFrameCallback((_) async {
                  if (!mounted || seq != _fetchSeq) return;
                  await FileImage(staleFile).evict().catchError((_) => false);
                  await MediaDiskCache.instance.invalidate(MediaDiskCache.bucketCovers, staleKey);
                  if (!mounted || seq != _fetchSeq) return;
                  setState(() => _cachedFile = null);
                  _syncDiskCover(ignoreLocal: true);
                });
              } else {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!mounted || seq != _fetchSeq) return;
                  if (staleKey.isNotEmpty) {
                    unawaited(MediaDiskCache.instance.invalidate(MediaDiskCache.bucketCovers, staleKey));
                  }
                  setState(() {
                    _cachedFile = null;
                    _fetchFailed = true;
                  });
                });
              }
            }
            return fallbackBox(ctx);
          },
        );
      }
      if (_fetchFailed) {
        return fallbackBox(context);
      }
      return Container(
        width: widget.width,
        height: widget.height,
        color: LiquidTokens.elevated(context),
        alignment: Alignment.center,
        child: const CupertinoActivityIndicator(radius: 10),
      );
    }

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
        : useLocalFile
            ? Image.file(
                File(localFilePath),
                width: widget.width,
                height: widget.height,
                fit: widget.fit,
                cacheWidth: resolvedCacheWidth,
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
                errorBuilder: (ctx, _, __) {
                  _localExistsCache.remove(localFilePath);
                  if (!_localFileFailed && urls.isNotEmpty) {
                    final seq = _fetchSeq;
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (!mounted || seq != _fetchSeq) return;
                      setState(() {
                        _localFileFailed = true;
                        _hasVerifiedLocalFile = false;
                      });
                      _syncDiskCover(ignoreLocal: true);
                    });
                    return Container(
                      width: widget.width,
                      height: widget.height,
                      color: LiquidTokens.elevated(ctx),
                      alignment: Alignment.center,
                      child: const CupertinoActivityIndicator(radius: 10),
                    );
                  }
                  return fallbackBox(ctx);
                },
              )
            : buildDiskOrLoadingChild();

    if (isBlurred) {
      child = RepaintBoundary(
        child: ImageFiltered(
          imageFilter: ImageFilter.blur(sigmaX: 6, sigmaY: 6),
          child: child,
        ),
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
  if (gridColumns >= 2 && gridColumns <= 6) {
    return gridColumns;
  }
  if (width >= 1640) return 6;
  if (width >= 1320) return 5;
  if (width >= 1000) return 4;
  return width >= 680 ? 3 : 2;
}

/// Resolves grid column count from an inner content width (e.g. inside a sidebar).
int resolveComicGridColumnsForContentWidth(double availableWidth, int gridColumns) {
  if (gridColumns >= 2 && gridColumns <= 6) {
    return gridColumns;
  }
  if (availableWidth >= 1260) return 6;
  if (availableWidth >= 1020) return 5;
  if (availableWidth >= 780) return 4;
  return availableWidth >= 560 ? 3 : 2;
}

/// Resolves grid column count using [MediaQuery.sizeOf].
int resolveComicGridColumns(BuildContext context, int gridColumns) {
  return resolveComicGridColumnsForWidth(MediaQuery.sizeOf(context).width, gridColumns);
}

/// Returns spacing and aspect ratio tuned per column density to avoid text/cover crowding.
ComicGridMetrics resolveComicGridMetrics(int crossCount) {
  if (crossCount >= 6) {
    return const ComicGridMetrics(
      crossAxisCount: 6,
      mainAxisSpacing: 12,
      crossAxisSpacing: 10,
      childAspectRatio: 0.53,
    );
  }
  if (crossCount == 5) {
    return const ComicGridMetrics(
      crossAxisCount: 5,
      mainAxisSpacing: 12,
      crossAxisSpacing: 10,
      childAspectRatio: 0.54,
    );
  }
  if (crossCount == 4) {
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

/// Reserves a deterministic vertical slot for [lines] of text so sibling cards
/// with 1-line vs 2-line titles (or optional meta rows) keep identical cover heights.
class FixedLineTextSlot extends StatelessWidget {
  final String text;
  final int lines;
  final TextStyle style;
  final AlignmentGeometry alignment;

  const FixedLineTextSlot({
    super.key,
    required this.text,
    required this.lines,
    required this.style,
    this.alignment = Alignment.topLeft,
  });

  @override
  Widget build(BuildContext context) {
    final fontSize = style.fontSize ?? 13.0;
    final lineHeight = style.height ?? 1.25;
    final scaledFontSize = MediaQuery.textScalerOf(context).scale(fontSize);
    final slotHeight = (scaledFontSize * lineHeight * lines).ceilToDouble();
    return SizedBox(
      width: double.infinity,
      height: slotHeight,
      child: text.isEmpty
          ? null
          : Align(
              alignment: alignment,
              child: Text(
                text,
                maxLines: lines,
                overflow: TextOverflow.ellipsis,
                style: style.copyWith(height: lineHeight),
                strutStyle: StrutStyle(
                  fontSize: fontSize,
                  height: lineHeight,
                  leading: 0,
                  forceStrutHeight: true,
                ),
              ),
            ),
    );
  }
}

/// Solid Reading Card with Clear Glass cover chips & smooth desktop hover interaction.
class ModernComicCard extends ConsumerStatefulWidget {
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
  ConsumerState<ModernComicCard> createState() => _ModernComicCardState();
}

class _ModernComicCardState extends ConsumerState<ModernComicCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final album = widget.album;
    final i18n = ref.watch(appI18nProvider);
    final gridSetting = ref.watch(hybridControllerProvider.select((s) => s.settings.gridColumns));
    final privacy = ref.watch(hybridControllerProvider.select((s) => s.settings.coverPrivacyMode));
    final resolvedColumns = resolveComicGridColumns(context, gridSetting);
    final categoryLabel = i18n.td(album.category.trim());
    final isDark = LiquidTokens.isDark(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final cardWidth = constraints.maxWidth.isFinite ? constraints.maxWidth : 150.0;
        final isCompact = cardWidth < 125;
        final isUltraCompact = cardWidth < 96;
        final useDesktopStyle = isDesktopPlatform || cardWidth >= 145;
        final outerRadius = isUltraCompact
            ? 14.0
            : (isCompact ? 17.0 : (useDesktopStyle ? 12.0 : 22.0));
        final innerRadius = isUltraCompact
            ? 10.0
            : (isCompact ? 12.0 : (useDesktopStyle ? 8.5 : 15.0));
        final cardPadding = isUltraCompact ? 4.5 : (isCompact ? 6.0 : (useDesktopStyle ? 6.0 : 8.0));
        final textPadH = isUltraCompact ? 2.0 : (isCompact ? 3.0 : (useDesktopStyle ? 3.0 : 4.0));
        final titleSize = isUltraCompact ? 10.5 : (isCompact ? 11.5 : (useDesktopStyle ? 13.0 : 13.5));
        final authorSize = isUltraCompact ? 9.5 : (isCompact ? 10.0 : (useDesktopStyle ? 11.5 : 11.5));
        final showSecondaryChips = !isCompact && (!useDesktopStyle || _hover);
        final hideRankBadge = isCompact || (!useDesktopStyle && resolvedColumns >= 3);
        final chipInset = isUltraCompact ? 4.0 : (isCompact ? 5.0 : 7.0);

        final cardBody = AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          padding: EdgeInsets.all(cardPadding),
          decoration: BoxDecoration(
            color: LiquidTokens.solid(context),
            borderRadius: BorderRadius.circular(outerRadius),
            border: Border.all(
              color: (_hover && useDesktopStyle)
                  ? LiquidTokens.accent(context).withValues(alpha: 0.48)
                  : LiquidTokens.separator(context),
              width: (_hover && useDesktopStyle) ? 1.0 : 0.9,
            ),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF132529).withValues(
                  alpha: isDark
                      ? (_hover ? 0.42 : 0.28)
                      : (_hover ? 0.11 : (useDesktopStyle ? 0.045 : 0.06)),
                ),
                blurRadius: _hover ? 18 : (useDesktopStyle ? 10 : 16),
                offset: Offset(0, _hover ? 6 : (useDesktopStyle ? 3 : 5)),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(innerRadius),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      AnimatedScale(
                        scale: (_hover && useDesktopStyle) ? 1.03 : 1.0,
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        child: ModernCoverImage(
                          coverUrl: album.coverUrl,
                          localPath: widget.localCoverPath,
                          fallbacks: album.coverFallbacks,
                          headers: album.coverHeaders,
                          borderRadius: 0,
                        ),
                      ),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: isCompact ? 28 : 44,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  const Color(0x000F1920),
                                  const Color(0xFF0F1920).withValues(alpha: isCompact ? 0.35 : 0.56),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (widget.rank != null && !hideRankBadge)
                        Positioned(
                          top: chipInset,
                          left: chipInset,
                          child: Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: isUltraCompact ? 5 : (isCompact ? 6 : 7.5),
                              vertical: isCompact ? 2 : 2.5,
                            ),
                            decoration: BoxDecoration(
                              color: widget.rank == 1
                                  ? const Color(0xFFB5751C)
                                  : widget.rank == 2
                                      ? const Color(0xFF4C5D57)
                                      : widget.rank == 3
                                          ? const Color(0xFF8C5824)
                                          : const Color(0xFF0F1920).withValues(alpha: 0.68),
                              borderRadius: BorderRadius.circular(useDesktopStyle ? 6 : 999),
                              border: Border.all(
                                color: CupertinoColors.white.withValues(alpha: 0.34),
                                width: 0.7,
                              ),
                            ),
                            child: Text(
                              '#${widget.rank}',
                              style: TextStyle(
                                fontSize: isUltraCompact ? 9 : (isCompact ? 9.5 : 10.5),
                                fontWeight: FontWeight.w700,
                                color: CupertinoColors.white,
                              ),
                            ),
                          ),
                        ),
                      if (widget.badge != null && widget.badge!.isNotEmpty)
                        Positioned(
                          top: chipInset,
                          right: chipInset,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: isUltraCompact ? 46 : (isCompact ? 64 : 96)),
                            child: Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: isUltraCompact ? 5 : (isCompact ? 6 : 7.5),
                                vertical: isCompact ? 2 : 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xCC111D25),
                                borderRadius: BorderRadius.circular(useDesktopStyle ? 6 : 999),
                                border: Border.all(
                                  color: CupertinoColors.white.withValues(alpha: 0.24),
                                  width: 0.6,
                                ),
                              ),
                              child: Text(
                                widget.badge!,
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
                            child: Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: isUltraCompact ? 5 : (isCompact ? 6 : 7.5),
                                vertical: isCompact ? 2 : 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xB3111D25),
                                borderRadius: BorderRadius.circular(useDesktopStyle ? 6 : 999),
                                border: Border.all(
                                  color: CupertinoColors.white.withValues(alpha: 0.22),
                                  width: 0.6,
                                ),
                              ),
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
                                    padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: const Color(0xCC0F1920),
                                      borderRadius: BorderRadius.circular(useDesktopStyle ? 5 : 999),
                                      border: Border.all(
                                        color: CupertinoColors.white.withValues(alpha: 0.22),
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
              ),
              SizedBox(height: isUltraCompact ? 4 : (isCompact ? 6 : 8)),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: textPadH),
                child: FixedLineTextSlot(
                  text: album.title.isEmpty ? 'JM${album.albumId}' : i18n.td(album.title),
                  lines: 2,
                  style: TextStyle(
                    fontSize: titleSize,
                    fontWeight: FontWeight.w600,
                    height: isCompact ? 1.2 : 1.28,
                    color: LiquidTokens.ink(context),
                  ),
                ),
              ),
              SizedBox(height: isCompact ? 2 : 3),
              Padding(
                padding: EdgeInsets.fromLTRB(textPadH, 0, textPadH, isCompact ? 1 : 2),
                child: FixedLineTextSlot(
                  text: album.author.isNotEmpty
                      ? i18n.td(album.author)
                      : (album.tags.isNotEmpty
                          ? album.tags.take(2).map((t) => '#${i18n.td(t)}').join(' ')
                          : (categoryLabel.isNotEmpty ? categoryLabel : i18n.s.featuredComic)),
                  lines: 1,
                  style: TextStyle(
                    fontSize: authorSize,
                    height: 1.22,
                    color: LiquidTokens.muted(context),
                  ),
                ),
              ),
            ],
          ),
        );

        return RepaintBoundary(
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hover = true),
            onExit: (_) => setState(() => _hover = false),
            child: useDesktopStyle
                ? GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onTap,
                    child: cardBody,
                  )
                : LiquidSpringControl(
                    onTap: widget.onTap,
                    child: cardBody,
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

class CommentCardTile extends ConsumerStatefulWidget {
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
  ConsumerState<CommentCardTile> createState() => _CommentCardTileState();
}

class _CommentCardTileState extends ConsumerState<CommentCardTile> {
  bool _revealed = false;
  final Set<String> _revealedReplies = <String>{};

  @override
  void didUpdateWidget(covariant CommentCardTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.comment.cid != widget.comment.cid) {
      _revealed = false;
      _revealedReplies.clear();
    }
  }

  String _previewRunes(String text, int maxRunes) {
    final norm = normalizeHalfWidth(text);
    if (norm.runes.length <= maxRunes) return norm;
    return '${String.fromCharCodes(norm.runes.take(maxRunes))}…';
  }

  Future<void> _openBlockSheet({
    required BuildContext context,
    required String content,
    required String username,
    required bool isReply,
    String? replyKey,
  }) async {
    final i18n = ref.read(appI18nProvider);
    final ctrl = ref.read(hybridControllerProvider.notifier);
    final normContent = normalizeHalfWidth(content);
    final cleanUser = normalizeHalfWidth(username);
    final hasContent = normContent.isNotEmpty;
    final hasUser = cleanUser.isNotEmpty;
    if (!hasContent && !hasUser) return;

    final previewText = hasContent ? '「${_previewRunes(normContent, 60)}」\n' : '';
    final action = await showCupertinoModalPopup<String>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(
          isReply ? i18n.s.commentBlockReplyActionTitle : i18n.s.commentBlockActionTitle,
        ),
        message: Text('$previewText${i18n.s.commentBlockActionMessage}'),
        actions: [
          if (hasContent)
            CupertinoActionSheetAction(
              isDestructiveAction: true,
              onPressed: () => Navigator.pop(ctx, 'content'),
              child: Text(i18n.s.commentBlockContentOption),
            ),
          if (hasContent)
            CupertinoActionSheetAction(
              onPressed: () => Navigator.pop(ctx, 'extract'),
              child: Text(i18n.s.commentBlockExtractOption),
            ),
          if (hasUser)
            CupertinoActionSheetAction(
              onPressed: () => Navigator.pop(ctx, 'user'),
              child: Text(
                i18n.fmt(
                  i18n.s.commentBlockUserOptionTpl,
                  {'user': i18n.td(cleanUser)},
                ),
              ),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(ctx),
          child: Text(i18n.s.cancel),
        ),
      ),
    );
    if (!mounted || action == null) return;

    void collapseTarget() {
      if (isReply && replyKey != null) {
        _revealedReplies.remove(replyKey);
      } else {
        _revealed = false;
      }
    }

    if (action == 'content') {
      final rule = buildCommentContentBlockRule(content);
      if (rule.isEmpty) return;
      await ctrl.addCommentBlockedKeyword(rule);
      if (!mounted) return;
      setState(collapseTarget);
    } else if (action == 'user') {
      final rule = buildCommentUserBlockRule(cleanUser);
      if (rule.isEmpty) return;
      await ctrl.addCommentBlockedKeyword(rule);
      if (!mounted) return;
      setState(collapseTarget);
    } else if (action == 'extract') {
      if (!context.mounted) return;
      final initial = normContent.runes.length > 120
          ? String.fromCharCodes(normContent.runes.take(120))
          : normContent;
      final customKeyword = await showCupertinoDialog<String>(
        context: context,
        builder: (_) => _CommentKeywordEditDialog(
          title: i18n.s.commentBlockExtractTitle,
          hint: i18n.s.commentBlockExtractHint,
          initialText: initial,
          confirmLabel: i18n.s.commentBlockAddConfirm,
          cancelLabel: i18n.s.cancel,
        ),
      );
      if (!mounted || customKeyword == null || customKeyword.isEmpty) return;
      await ctrl.addCommentBlockedKeyword(customKeyword);
      if (!mounted) return;
      setState(collapseTarget);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final blockedKeywords = ref.watch(
      hybridControllerProvider.select((s) => s.settings.commentBlockedKeywords),
    );
    final c = widget.comment;
    final matchedKeyword = matchCommentBlockedKeyword(
      c.content,
      blockedKeywords,
      username: c.username,
    );
    if (matchedKeyword != null && !_revealed) {
      final label = formatCommentBlockRuleLabel(matchedKeyword);
      return Container(
        margin: const EdgeInsets.only(bottom: 12),
        child: LiquidSolidCard(
          borderRadius: 18,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              Icon(
                CupertinoIcons.eye_slash,
                size: 16,
                color: LiquidTokens.muted(context),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  i18n.fmt(
                    i18n.s.commentBlockedBannerTpl,
                    {'keyword': label},
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: LiquidTokens.muted(context),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: () => setState(() => _revealed = true),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: LiquidTokens.accentSoft(context),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    i18n.s.commentBlockedReveal,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: LiquidTokens.accentStrong(context),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final onReply = widget.onReply;
    final onOpenAlbum = widget.onOpenAlbum;
    final name = c.username.isEmpty ? i18n.s.anonymousReader : i18n.td(c.username);
    final avatarColor =
        CommentCardTile._avatarPalette[name.hashCode.abs() % CommentCardTile._avatarPalette.length];

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      child: LiquidSolidCard(
        borderRadius: 22,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (matchedKeyword != null && _revealed) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: LiquidTokens.elevated(context),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(CupertinoIcons.eye_slash, size: 12, color: LiquidTokens.muted(context)),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        i18n.fmt(
                          i18n.s.commentBlockedRevealedTpl,
                          {'keyword': formatCommentBlockRuleLabel(matchedKeyword, maxChars: 18)},
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: LiquidTokens.muted(context)),
                      ),
                    ),
                    const SizedBox(width: 6),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _revealed = false),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                        child: Text(
                          i18n.s.commentBlockedRehide,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: LiquidTokens.muted(context),
                          ),
                        ),
                      ),
                    ),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        ref
                            .read(hybridControllerProvider.notifier)
                            .removeCommentBlockedKeyword(matchedKeyword);
                        setState(() => _revealed = false);
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                        child: Text(
                          i18n.s.commentBlockedUnblock,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: LiquidTokens.accentStrong(context),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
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
                if (c.content.trim().isNotEmpty || c.username.trim().isNotEmpty) ...[
                  const SizedBox(width: 4),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _openBlockSheet(
                      context: context,
                      content: c.content,
                      username: c.username,
                      isReply: false,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Icon(
                        CupertinoIcons.eye_slash,
                        size: 15,
                        color: LiquidTokens.muted(context).withValues(alpha: 0.78),
                      ),
                    ),
                  ),
                ],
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
                  children: c.replies.asMap().entries.map((entry) {
                    final r = entry.value;
                    final repKey = r.cid.isNotEmpty ? r.cid : '${entry.key}';
                    final repMatch = matchCommentBlockedKeyword(
                      r.content,
                      blockedKeywords,
                      username: r.username,
                    );
                    if (repMatch != null && !_revealedReplies.contains(repKey)) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: GestureDetector(
                          onTap: () => setState(() => _revealedReplies.add(repKey)),
                          child: Text(
                            i18n.fmt(
                              i18n.s.commentReplyBlockedTpl,
                              {'keyword': formatCommentBlockRuleLabel(repMatch)},
                            ),
                            style: TextStyle(
                              fontSize: 12,
                              fontStyle: FontStyle.italic,
                              color: LiquidTokens.muted(context),
                            ),
                          ),
                        ),
                      );
                    }
                    final repRevealed = repMatch != null && _revealedReplies.contains(repKey);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Text.rich(
                                  TextSpan(
                                    children: [
                                      TextSpan(
                                        text: '${r.username.isEmpty ? i18n.s.anonymous : i18n.td(r.username)}：',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          color: LiquidTokens.accentStrong(context),
                                        ),
                                      ),
                                      TextSpan(text: i18n.td(r.content)),
                                    ],
                                  ),
                                  style: const TextStyle(fontSize: 12.5, height: 1.45),
                                ),
                              ),
                              if (r.content.trim().isNotEmpty || r.username.trim().isNotEmpty)
                                GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => _openBlockSheet(
                                    context: context,
                                    content: r.content,
                                    username: r.username,
                                    isReply: true,
                                    replyKey: repKey,
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(8, 2, 2, 2),
                                    child: Icon(
                                      CupertinoIcons.eye_slash,
                                      size: 13,
                                      color: LiquidTokens.muted(context).withValues(alpha: 0.65),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          if (repRevealed)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Row(
                                children: [
                                  GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => setState(() => _revealedReplies.remove(repKey)),
                                    child: Text(
                                      i18n.s.commentBlockedRehide,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: LiquidTokens.muted(context),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      ref
                                          .read(hybridControllerProvider.notifier)
                                          .removeCommentBlockedKeyword(repMatch);
                                      setState(() => _revealedReplies.remove(repKey));
                                    },
                                    child: Text(
                                      i18n.s.commentBlockedUnblock,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: LiquidTokens.accentStrong(context),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    );
                  }).toList(),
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
  final result = await showAdaptiveSheet<bool>(
    context: context,
    maxWidth: 420,
    useRootNavigator: true,
    builder: (ctx) => const _AccountLoginSheet(),
  );
  return result == true;
}

class _AccountLoginSheet extends ConsumerStatefulWidget {
  const _AccountLoginSheet();

  @override
  ConsumerState<_AccountLoginSheet> createState() => _AccountLoginSheetState();
}

class _AccountLoginSheetState extends ConsumerState<_AccountLoginSheet> {
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _passFocusNode = FocusNode();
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
    final saved = await ref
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
    _passFocusNode.dispose();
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
      await ref.read(hybridControllerProvider.notifier).login(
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
    final mode = ref.watch(hybridControllerProvider.select((s) => s.activeMode));
    final modeLabel = mode == ActiveMode.lanServer ? i18n.s.loginChannelLan : i18n.s.loginChannelDirect;

    final isDialog = isAdaptiveDialogPresentation(context);
    final inner = SafeArea(
      top: false,
      child: SingleChildScrollView(
        child: Padding(
          padding: EdgeInsets.fromLTRB(22, isDialog ? 20 : 14, 22, isDialog ? 22 : 28),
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
              const SizedBox(height: 16),
            ],
            Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.asset('assets/icon/app_icon_ui.png', width: 38, height: 38),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(i18n.s.loginSheetTitle, style: const TextStyle(fontSize: 17.5, fontWeight: FontWeight.w700)),
                      Text(
                        i18n.fmt(i18n.s.loginChannelTpl, {'channel': modeLabel}),
                        style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                      ),
                    ],
                  ),
                ),
                if (isDialog)
                  DesktopIconButton(
                    icon: CupertinoIcons.xmark,
                    size: 28,
                    iconSize: 14,
                    onTap: () => Navigator.of(context).pop(false),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            CupertinoTextField(
              controller: _userCtrl,
              autofocus: isDialog,
              placeholder: i18n.s.usernameOrEmail,
              textInputAction: TextInputAction.next,
              style: TextStyle(color: LiquidTokens.ink(context), fontSize: 14),
              placeholderStyle: TextStyle(
                color: LiquidTokens.muted(context).withValues(alpha: 0.7),
                fontSize: 14,
              ),
              onChanged: (_) => _userEditedFields = true,
              onSubmitted: (_) => _passFocusNode.requestFocus(),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: BoxDecoration(
                color: LiquidTokens.solid(context),
                borderRadius: BorderRadius.circular(isDialog ? 10 : 999),
                border: Border.all(color: LiquidTokens.separator(context)),
              ),
            ),
            const SizedBox(height: 10),
            CupertinoTextField(
              controller: _passCtrl,
              focusNode: _passFocusNode,
              placeholder: i18n.s.password,
              obscureText: _obscurePassword,
              textInputAction: TextInputAction.done,
              style: TextStyle(color: LiquidTokens.ink(context), fontSize: 14),
              placeholderStyle: TextStyle(
                color: LiquidTokens.muted(context).withValues(alpha: 0.7),
                fontSize: 14,
              ),
              onChanged: (_) => _userEditedFields = true,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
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
                borderRadius: BorderRadius.circular(isDialog ? 10 : 999),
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
                          await ref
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
            isDialog
                ? DesktopHoverButton(
                    label: i18n.s.login,
                    variant: DesktopButtonVariant.primary,
                    height: 42,
                    fontSize: 14.5,
                    loading: _submitting,
                    onTap: _submitting ? null : _submit,
                  )
                : LiquidSpringControl(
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
    );
    if (isDialog) return inner;
    final media = MediaQuery.of(context);
    final maxViewport = math.max(0.0, media.size.height - media.viewInsets.bottom);
    final upper = math.min(maxViewport, media.size.height * 0.84);
    final maxSheetHeight = (maxViewport * 0.86).clamp(math.min(220.0, upper), upper).toDouble();
    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxSheetHeight),
        child: ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
          child: LiquidGlassSurface(
            variant: LiquidGlassVariant.tinted,
            borderRadius: LiquidTokens.radiusSheet,
            child: inner,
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

    if (isDesktopLayout(context)) {
      return Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 8),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            DesktopHoverButton(
              label: i18n.s.prevPage,
              icon: CupertinoIcons.chevron_left,
              variant: DesktopButtonVariant.secondary,
              height: 34,
              onTap: canPrev ? () => widget.onPageChange(widget.page - 1) : null,
            ),
            const SizedBox(width: 10),
            Container(
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: LiquidTokens.accentSoft(context),
                borderRadius: BorderRadius.circular(9),
              ),
              alignment: Alignment.center,
              child: Text(
                pageText,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: LiquidTokens.accentStrong(context),
                ),
              ),
            ),
            const SizedBox(width: 10),
            DesktopHoverButton(
              label: i18n.s.nextPage,
              trailingIcon: CupertinoIcons.chevron_right,
              variant: DesktopButtonVariant.secondary,
              height: 34,
              onTap: canNext ? () => widget.onPageChange(widget.page + 1) : null,
            ),
            Container(
              width: 0.8,
              height: 20,
              margin: const EdgeInsets.symmetric(horizontal: 14),
              color: LiquidTokens.separator(context),
            ),
            SizedBox(
              width: 64,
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
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: LiquidTokens.separator(context)),
                ),
                onSubmitted: (_) => _submitJump(),
              ),
            ),
            const SizedBox(width: 8),
            DesktopHoverButton(
              label: i18n.s.jump,
              variant: DesktopButtonVariant.primary,
              height: 34,
              onTap: _submitJump,
            ),
          ],
        ),
      );
    }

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

    await showAdaptiveSheet<void>(
      context: context,
      maxWidth: 480,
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

          final isDialog = isAdaptiveDialogPresentation(ctx);
          final sheetBody = SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(18, isDialog ? 16 : 12, 18, isDialog ? 18 : 22),
              child: SizedBox(
                height: isDialog ? 380 : MediaQuery.of(ctx).size.height * 0.56,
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
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CupertinoButton(
                              padding: EdgeInsets.zero,
                              onPressed: createAndAdd,
                              child: Text(i18n.s.newPlus),
                            ),
                            if (isDialog) ...[
                              const SizedBox(width: 8),
                              DesktopIconButton(
                                icon: CupertinoIcons.xmark,
                                size: 28,
                                iconSize: 14,
                                onTap: () => Navigator.of(ctx).pop(),
                              ),
                            ],
                          ],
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
          );
          if (isDialog) return sheetBody;
          return ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(LiquidTokens.radiusSheet)),
            child: LiquidGlassSurface(
              variant: LiquidGlassVariant.tinted,
              borderRadius: LiquidTokens.radiusSheet,
              child: sheetBody,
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

class _CommentKeywordEditDialog extends StatefulWidget {
  final String title;
  final String hint;
  final String initialText;
  final String confirmLabel;
  final String cancelLabel;

  const _CommentKeywordEditDialog({
    required this.title,
    required this.hint,
    required this.initialText,
    required this.confirmLabel,
    required this.cancelLabel,
  });

  @override
  State<_CommentKeywordEditDialog> createState() => _CommentKeywordEditDialogState();
}

class _CommentKeywordEditDialogState extends State<_CommentKeywordEditDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final clean = normalizeHalfWidth(_controller.text);
    if (clean.isEmpty) return;
    Navigator.pop(context, clean);
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoAlertDialog(
      title: Text(widget.title),
      content: Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.hint,
              style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
            ),
            const SizedBox(height: 10),
            CupertinoTextField(
              controller: _controller,
              autofocus: true,
              maxLines: 3,
              minLines: 1,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actions: [
        CupertinoDialogAction(
          onPressed: () => Navigator.pop(context),
          child: Text(widget.cancelLabel),
        ),
        CupertinoDialogAction(
          isDefaultAction: true,
          onPressed: _submit,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
