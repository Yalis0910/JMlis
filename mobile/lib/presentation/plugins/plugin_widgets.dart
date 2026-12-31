import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../../plugins/models/plugin_models.dart';
import '../../plugins/providers/plugin_controller.dart';
import '../../plugins/runtime/browser_transport.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/liquid_glass.dart';
import 'plugin_ui_primitives.dart';

String pluginMediaTypeLabel(PluginMediaType type) => switch (type) {
      PluginMediaType.comic => '漫画',
      PluginMediaType.novel => '小说',
      PluginMediaType.video => '视频',
      PluginMediaType.mixed => '综合',
    };

String pluginCategoryLabel(String category) => switch (category) {
      'doujin' => '同人',
      'gallery' => '图集',
      'illustration' => '插画',
      'novel' => '小说',
      'anime' => '动漫',
      'jav' => 'JAV',
      'adult' => '综合',
      'shortvideo' => '短视频',
      'aiDrama' => 'AI短剧',
      'recording' => '录播',
      'live' => '直播',
      'asmr' => 'ASMR',
      'feed' => '吃瓜图文',
      'other' => '其他',
      _ => category,
    };

IconData pluginMediaTypeIcon(PluginMediaType type) => switch (type) {
      PluginMediaType.comic => CupertinoIcons.book_circle,
      PluginMediaType.novel => CupertinoIcons.doc_text,
      PluginMediaType.video => CupertinoIcons.play_circle,
      PluginMediaType.mixed => CupertinoIcons.square_grid_2x2,
    };

String pluginMediaTypesSummary(
  PluginMediaType type,
  List<PluginMediaType> mediaTypes,
) {
  if (type.isConcrete) return pluginMediaTypeLabel(type);
  final concrete = mediaTypes.where((e) => e.isConcrete).toList(growable: false);
  if (concrete.isEmpty) return '综合';
  return '综合 · ${concrete.map(pluginMediaTypeLabel).join('/')}';
}

String pluginManifestTypeSummary(PluginManifest m) =>
    pluginMediaTypesSummary(m.type, m.effectiveMediaTypes);

String pluginRepoEntryTypeSummary(PluginRepoEntry e) =>
    pluginMediaTypesSummary(e.type, e.effectiveMediaTypes);

class PluginMediaTypeBadge extends StatelessWidget {
  final PluginMediaType mediaType;
  final bool compact;
  final bool overlay;

  const PluginMediaTypeBadge({
    super.key,
    required this.mediaType,
    this.compact = false,
    this.overlay = false,
  });

  @override
  Widget build(BuildContext context) {
    final label = pluginMediaTypeLabel(mediaType);
    final accent = LiquidTokens.accentStrong(context);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5 : 7,
        vertical: compact ? 1.5 : 2,
      ),
      decoration: BoxDecoration(
        color: overlay
            ? const Color(0xFF0F1920).withValues(alpha: 0.68)
            : accent.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(overlay ? 5 : 999),
        border: overlay
            ? Border.all(
                color: CupertinoColors.white.withValues(alpha: 0.24),
                width: 0.5,
              )
            : null,
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: compact ? 9.5 : 10.5,
          fontWeight: FontWeight.w600,
          height: 1.15,
          color: overlay ? CupertinoColors.white : accent,
        ),
      ),
    );
  }
}

Color parsePluginColor(String raw, Color fallback) {
  final clean = raw.trim().replaceFirst('#', '');
  if (clean.length == 6) {
    final val = int.tryParse('FF$clean', radix: 16);
    if (val != null) return Color(val);
  }
  return fallback;
}

String formatPluginBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

String formatPluginCount(int count) {
  if (count >= 100000000) {
    return '${(count / 100000000).toStringAsFixed(1)}亿';
  }
  if (count >= 10000) {
    return '${(count / 10000).toStringAsFixed(1)}万';
  }
  return '$count';
}

/// Resolves plugin grid column count and aspect ratio from the global
/// `hybrid_grid_columns` setting (`0` = auto, `2..6` = explicit override).
ComicGridMetrics resolvePluginGridMetrics({
  required double viewportWidth,
  required double contentWidth,
  required int gridColumns,
  required bool desktop,
  required bool landscape,
  bool square = false,
}) {
  if (!landscape && !square) {
    final crossCount = desktop
        ? resolveComicGridColumnsForContentWidth(contentWidth, gridColumns)
        : resolveComicGridColumnsForWidth(viewportWidth, gridColumns);
    return resolveComicGridMetrics(crossCount);
  }
  if (square) {
    final int crossCount;
    if (gridColumns >= 2 && gridColumns <= 6) {
      crossCount = gridColumns;
    } else if (desktop) {
      crossCount = contentWidth >= 1120 ? 5 : (contentWidth >= 760 ? 4 : 3);
    } else {
      crossCount = viewportWidth >= 680 ? 3 : 2;
    }
    return ComicGridMetrics(
      crossAxisCount: crossCount,
      mainAxisSpacing: crossCount >= 4 ? 10 : 12,
      crossAxisSpacing: crossCount >= 4 ? 8 : 12,
      childAspectRatio: crossCount >= 4 ? 0.74 : 0.78,
    );
  }
  final int crossCount;
  if (gridColumns >= 2 && gridColumns <= 6) {
    crossCount = gridColumns;
  } else if (desktop) {
    crossCount = contentWidth >= 1120 ? 4 : (contentWidth >= 740 ? 3 : 2);
  } else {
    crossCount = viewportWidth >= 680 ? 3 : 2;
  }
  if (crossCount >= 4) {
    return ComicGridMetrics(
      crossAxisCount: crossCount,
      mainAxisSpacing: 10,
      crossAxisSpacing: 8,
      childAspectRatio: 0.90,
    );
  }
  if (crossCount == 3) {
    return const ComicGridMetrics(
      crossAxisCount: 3,
      mainAxisSpacing: 10,
      crossAxisSpacing: 10,
      childAspectRatio: 0.98,
    );
  }
  return const ComicGridMetrics(
    crossAxisCount: 2,
    mainAxisSpacing: 12,
    crossAxisSpacing: 12,
    childAspectRatio: 1.08,
  );
}

/// Cover widget inheriting `CoverPrivacyMode` (`show` / `blur` / `hide` +
/// custom hidden cover image) and loading plugin covers through `PluginHostBridge`.
class PluginCoverImage extends ConsumerStatefulWidget {
  final String pluginKey;
  final String url;
  final List<String> fallbackUrls;
  final double? width;
  final double? height;
  final double borderRadius;
  final BoxFit fit;
  final IconData fallbackIcon;
  final bool allowPreview;
  final bool tapToPreview;

  const PluginCoverImage({
    super.key,
    required this.pluginKey,
    required this.url,
    this.fallbackUrls = const [],
    this.width,
    this.height,
    this.borderRadius = 12,
    this.fit = BoxFit.cover,
    this.fallbackIcon = CupertinoIcons.photo,
    this.allowPreview = true,
    this.tapToPreview = false,
  });

  @override
  ConsumerState<PluginCoverImage> createState() => _PluginCoverImageState();
}

class _PluginCoverImageState extends ConsumerState<PluginCoverImage> {
  File? _file;
  bool _loading = false;
  String _loadedKey = '';
  bool _retriedAfterDecodeError = false;
  bool _loadScheduled = false;
  bool _tempReveal = false;
  bool _fromSyncCache = false;
  CoverPrivacyMode? _lastPrivacy;

  String get _currentKey =>
      '${widget.pluginKey}|${widget.url}|${widget.fallbackUrls.join('\x00')}';

  bool get _hasAnyUrl =>
      widget.url.trim().isNotEmpty || widget.fallbackUrls.any((u) => u.trim().isNotEmpty);

  @override
  void initState() {
    super.initState();
    final privacy = ref.read(hybridControllerProvider).settings.coverPrivacyMode;
    if (privacy != CoverPrivacyMode.hide && _hasAnyUrl) {
      final cached = ref.read(pluginControllerProvider.notifier).peekCachedCoverSync(
            pluginKey: widget.pluginKey,
            coverUrl: widget.url,
            fallbackUrls: widget.fallbackUrls,
          );
      if (cached != null) {
        _file = cached;
        _loadedKey = _currentKey;
        _fromSyncCache = true;
      } else {
        _loading = true;
        _loadedKey = _currentKey;
        _fromSyncCache = false;
        unawaited(_fetchAsync(_currentKey, widget.url, widget.fallbackUrls));
      }
    } else if (!_hasAnyUrl) {
      _loadedKey = _currentKey;
    }
  }

  @override
  void didUpdateWidget(covariant PluginCoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pluginKey != widget.pluginKey ||
        oldWidget.url != widget.url ||
        !listEquals(oldWidget.fallbackUrls, widget.fallbackUrls)) {
      _retriedAfterDecodeError = false;
      _tempReveal = false;
      final privacy = ref.read(hybridControllerProvider).settings.coverPrivacyMode;
      if (privacy == CoverPrivacyMode.hide) {
        _file = null;
        _loading = false;
        _loadedKey = '';
        return;
      }
      _load();
    }
  }

  Future<void> _fetchAsync(String key, String primaryUrl, List<String> fallbacks) async {
    final file = await ref.read(pluginControllerProvider.notifier).fetchCoverFile(
          pluginKey: widget.pluginKey,
          coverUrl: primaryUrl,
          fallbackUrls: fallbacks,
        );
    if (!mounted || _loadedKey != key) return;
    setState(() {
      _file = file;
      _loading = false;
    });
  }

  void _load() {
    final key = _currentKey;
    if (_loadedKey == key) return;
    _loadedKey = key;
    if (!_hasAnyUrl) {
      if (mounted) {
        setState(() {
          _file = null;
          _loading = false;
        });
      }
      return;
    }
    final cached = ref.read(pluginControllerProvider.notifier).peekCachedCoverSync(
          pluginKey: widget.pluginKey,
          coverUrl: widget.url,
          fallbackUrls: widget.fallbackUrls,
        );
    if (cached != null) {
      if (mounted) {
        setState(() {
          _file = cached;
          _loading = false;
          _fromSyncCache = true;
        });
      }
      return;
    }
    if (mounted) {
      setState(() {
        _file = null;
        _loading = true;
        _fromSyncCache = false;
      });
    }
    unawaited(_fetchAsync(key, widget.url, widget.fallbackUrls));
  }

  void _handleDecodeError() {
    if (_retriedAfterDecodeError) return;
    _retriedAfterDecodeError = true;
    final key = _currentKey;
    final failedFile = _file;
    final ctrl = ref.read(pluginControllerProvider.notifier);
    final fallbacks = widget.fallbackUrls.where((u) => u.trim().isNotEmpty).toList(growable: false);
    final primaryUrl = widget.url.trim();
    unawaited(() async {
      if (failedFile != null) {
        try {
          await FileImage(failedFile).evict();
        } catch (_) {}
      }
      if (primaryUrl.isNotEmpty) {
        await ctrl.invalidateCachedCover(pluginKey: widget.pluginKey, coverUrl: primaryUrl);
      }
      for (final fb in fallbacks) {
        await ctrl.invalidateCachedCover(pluginKey: widget.pluginKey, coverUrl: fb);
      }
      if (!mounted || _loadedKey != key) return;
      File? next;
      if (fallbacks.isNotEmpty) {
        next = await ctrl.fetchCoverFile(
          pluginKey: widget.pluginKey,
          coverUrl: fallbacks.first,
          fallbackUrls: [
            ...fallbacks.skip(1),
            if (primaryUrl.isNotEmpty) primaryUrl,
          ],
        );
      } else if (primaryUrl.isNotEmpty) {
        next = await ctrl.fetchCoverFile(
          pluginKey: widget.pluginKey,
          coverUrl: primaryUrl,
        );
      }
      if (!mounted || _loadedKey != key) return;
      setState(() {
        _file = next;
        _loading = false;
      });
    }());
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final privacy = ref.watch(hybridControllerProvider.select((s) => s.settings.coverPrivacyMode));
    final customHidden =
        ref.watch(hybridControllerProvider.select((s) => s.settings.customHiddenCoverPath));

    if (_lastPrivacy != null && _lastPrivacy != privacy && _tempReveal) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _tempReveal = false);
      });
    }
    _lastPrivacy = privacy;

    if (privacy == CoverPrivacyMode.hide) {
      return HiddenCoverView(
        customCoverPath: customHidden,
        width: widget.width,
        height: widget.height,
        borderRadius: widget.borderRadius,
        fit: widget.fit,
      );
    }

    if (_loadedKey != _currentKey && !_loading && !_loadScheduled) {
      _loadScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _loadScheduled = false;
        if (mounted) _load();
      });
    }

    Widget content;
    if (_file != null) {
      final img = Image.file(
        _file!,
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) {
          if (!_retriedAfterDecodeError && _hasAnyUrl) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _handleDecodeError();
            });
          }
          return _fallback(context);
        },
      );
      content = _fromSyncCache
          ? img
          : TweenAnimationBuilder<double>(
              tween: Tween(begin: 0.0, end: 1.0),
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              builder: (_, val, child) => Opacity(opacity: val, child: child),
              child: img,
            );
    } else if (_loading) {
      content = Container(
        width: widget.width,
        height: widget.height,
        color: LiquidTokens.elevated(context),
        alignment: Alignment.center,
        child: Icon(
          widget.fallbackIcon,
          size: 20,
          color: LiquidTokens.muted(context).withValues(alpha: 0.24),
        ),
      );
    } else {
      content = _fallback(context);
    }

    final hasImage = _file != null;
    final isBlurred = privacy == CoverPrivacyMode.blur && !_tempReveal && hasImage;
    final explicitSizeTooSmall = (widget.width != null && widget.width! < 72) ||
        (widget.height != null && widget.height! < 44);
    final showPreviewOverlay = widget.allowPreview &&
        !explicitSizeTooSmall &&
        privacy == CoverPrivacyMode.blur &&
        hasImage;

    if (isBlurred) {
      content = RepaintBoundary(
        child: ImageFiltered(
          imageFilter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
          child: content,
        ),
      );
    }

    Widget buildEyeToggle() => Positioned(
          right: 7,
          bottom: 8,
          child: Semantics(
            button: true,
            label: isBlurred ? i18n.s.previewCover : i18n.s.blurCover,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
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
        );

    if (showPreviewOverlay) {
      final baseContent = widget.tapToPreview
          ? MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _tempReveal = !_tempReveal),
                child: content,
              ),
            )
          : content;
      if (widget.width == null || widget.height == null) {
        content = LayoutBuilder(
          builder: (_, constraints) {
            final enoughW = !constraints.hasBoundedWidth || constraints.maxWidth >= 72;
            final enoughH = !constraints.hasBoundedHeight || constraints.maxHeight >= 44;
            if (!enoughW || !enoughH) return baseContent;
            return Stack(
              fit: StackFit.passthrough,
              children: [baseContent, buildEyeToggle()],
            );
          },
        );
      } else {
        content = Stack(
          fit: StackFit.passthrough,
          children: [baseContent, buildEyeToggle()],
        );
      }
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: SizedBox(
        width: widget.width,
        height: widget.height,
        child: content,
      ),
    );
  }

  Widget _fallback(BuildContext context) {
    return Container(
      width: widget.width,
      height: widget.height,
      color: LiquidTokens.elevated(context),
      alignment: Alignment.center,
      child: Icon(
        widget.fallbackIcon,
        size: 24,
        color: LiquidTokens.muted(context).withValues(alpha: 0.5),
      ),
    );
  }
}

class PluginErrorView extends StatelessWidget {
  final Object error;
  final VoidCallback? onRetry;
  final VoidCallback? onOpenAccount;
  final VoidCallback? onSolveChallenge;

  const PluginErrorView({
    super.key,
    required this.error,
    this.onRetry,
    this.onOpenAccount,
    this.onSolveChallenge,
  });

  @override
  Widget build(BuildContext context) {
    final pluginErr = error is PluginException ? error as PluginException : null;
    final code = pluginErr?.code;
    final title = switch (code) {
      PluginErrorCode.cloudflare => '需要完成安全验证',
      PluginErrorCode.confirmRequired => '需要年龄或访问确认',
      PluginErrorCode.loginRequired => '需要登录站点账号',
      PluginErrorCode.notFound => '未找到相关内容',
      PluginErrorCode.blocked => '访问被拦截或触发限流',
      PluginErrorCode.timeout => '请求超时',
      PluginErrorCode.network => '网络连接失败',
      PluginErrorCode.parse => '插件解析失败（可能站点已改版）',
      _ => '加载失败',
    };
    final subtitle = pluginErr?.message ?? '$error'.replaceFirst('Exception: ', '');
    final iconData = switch (code) {
      PluginErrorCode.cloudflare => CupertinoIcons.shield_lefthalf_fill,
      PluginErrorCode.confirmRequired => CupertinoIcons.checkmark_shield,
      PluginErrorCode.loginRequired => CupertinoIcons.person_crop_circle_badge_exclam,
      PluginErrorCode.network || PluginErrorCode.timeout => CupertinoIcons.wifi_exclamationmark,
      PluginErrorCode.notFound => CupertinoIcons.search,
      PluginErrorCode.blocked => CupertinoIcons.hand_raised,
      _ => CupertinoIcons.exclamationmark_triangle,
    };
    final accent = switch (code) {
      PluginErrorCode.cloudflare || PluginErrorCode.confirmRequired =>
        LiquidTokens.accentStrong(context),
      PluginErrorCode.loginRequired => LiquidTokens.accent(context),
      PluginErrorCode.blocked || PluginErrorCode.parse =>
        LiquidTokens.isDark(context) ? LiquidTokens.dangerDark : LiquidTokens.dangerLight,
      _ => LiquidTokens.muted(context),
    };
    final hasChallengeAction = onSolveChallenge != null &&
        (code == PluginErrorCode.cloudflare || code == PluginErrorCode.confirmRequired);

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: LiquidSolidCard(
            borderRadius: 18,
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 26),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 62,
                  height: 62,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.11),
                    shape: BoxShape.circle,
                    border: Border.all(color: accent.withValues(alpha: 0.22), width: 0.9),
                  ),
                  alignment: Alignment.center,
                  child: Icon(iconData, size: 26, color: accent),
                ),
                const SizedBox(height: 14),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: LiquidTokens.ink(context),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  subtitle,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.48,
                    color: LiquidTokens.muted(context),
                  ),
                ),
                if (code == PluginErrorCode.cloudflare ||
                    code == PluginErrorCode.confirmRequired) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                    decoration: BoxDecoration(
                      color: LiquidTokens.accentSoft(context),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      onSolveChallenge != null
                          ? '提示：点击「去验证并重试」将在隔离浏览器中完成人机/年龄确认，完成后自动同步 Cookie 并重试一次。'
                          : '提示：可在「插件管理 → 站点账号」中打开内置浏览器或手动导入 Cookie。',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: LiquidTokens.accentStrong(context),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    if (hasChallengeAction)
                      CupertinoButton.filled(
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
                        minimumSize: Size.zero,
                        borderRadius: BorderRadius.circular(10),
                        onPressed: onSolveChallenge,
                        child: const Text('去验证并重试', style: TextStyle(fontSize: 13.5)),
                      ),
                    if (onRetry != null)
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
                        minimumSize: Size.zero,
                        borderRadius: BorderRadius.circular(10),
                        color: hasChallengeAction
                            ? LiquidTokens.elevated(context)
                            : LiquidTokens.scene(context),
                        onPressed: onRetry,
                        child: Text(
                          '重试',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: hasChallengeAction
                                ? LiquidTokens.ink(context)
                                : CupertinoColors.white,
                          ),
                        ),
                      ),
                    if (onOpenAccount != null &&
                        (code == PluginErrorCode.loginRequired ||
                            code == PluginErrorCode.cloudflare ||
                            code == PluginErrorCode.confirmRequired))
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                        minimumSize: Size.zero,
                        borderRadius: BorderRadius.circular(10),
                        color: LiquidTokens.accentSoft(context),
                        onPressed: onOpenAccount,
                        child: Text(
                          '账号 / 导入 Cookie',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: LiquidTokens.accentStrong(context),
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
    );
  }
}

Future<void> showPluginAccountSheet(
  BuildContext context,
  WidgetRef ref,
  InstalledPluginRecord plugin,
) async {
  await showAdaptiveSheet<void>(
    context: context,
    maxWidth: 480,
    builder: (ctx) => _PluginAccountSheet(plugin: plugin),
  );
}

class _PluginAccountSheet extends ConsumerStatefulWidget {
  final InstalledPluginRecord plugin;

  const _PluginAccountSheet({required this.plugin});

  @override
  ConsumerState<_PluginAccountSheet> createState() => _PluginAccountSheetState();
}

class _PluginAccountSheetState extends ConsumerState<_PluginAccountSheet> {
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _cookieCtrl = TextEditingController();
  bool _busy = false;
  String? _statusMsg;
  List<String> _cookieNames = const [];
  PluginAccountStatus? _account;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _userCtrl.dispose();
    _passCtrl.dispose();
    _cookieCtrl.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final ctrl = ref.read(pluginControllerProvider.notifier);
    try {
      final bridge = await ctrl.bridgeFor(widget.plugin.key);
      final names = await bridge.listCookieNames();
      final status = await ctrl.checkAccount(widget.plugin.key);
      if (mounted) {
        setState(() {
          _cookieNames = names;
          _account = status;
        });
      }
    } catch (_) {}
  }

  Future<void> _doPasswordLogin() async {
    final u = _userCtrl.text.trim();
    final p = _passCtrl.text;
    if (u.isEmpty || p.isEmpty) return;
    setState(() {
      _busy = true;
      _statusMsg = null;
    });
    try {
      final status = await ref.read(pluginControllerProvider.notifier).loginWithPassword(
            widget.plugin.key,
            username: u,
            password: p,
          );
      if (mounted) {
        setState(() {
          _account = status;
          _statusMsg = '登录成功：${status.username}';
          _passCtrl.clear();
        });
      }
    } catch (e) {
      if (mounted) setState(() => _statusMsg = '登录失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _doImportCookies() async {
    final raw = _cookieCtrl.text.trim();
    if (raw.isEmpty) return;
    setState(() {
      _busy = true;
      _statusMsg = null;
    });
    try {
      final count = await ref.read(pluginControllerProvider.notifier).importCookies(
            widget.plugin.key,
            rawCookieHeader: raw,
          );
      if (!mounted) return;
      _cookieCtrl.clear();
      await _refresh();
      if (mounted) setState(() => _statusMsg = '已加密导入 $count 项 Cookie');
    } catch (e) {
      if (mounted) setState(() => _statusMsg = '导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openWebViewLogin() async {
    final m = widget.plugin.manifest;
    final loginUrl = m.account?.loginUrl.isNotEmpty == true
        ? m.account!.loginUrl
        : (m.homepage.isNotEmpty
            ? m.homepage
            : (m.domains.isNotEmpty ? 'https://${m.domains.first}' : ''));
    if (loginUrl.isEmpty) return;
    setState(() {
      _busy = true;
      _statusMsg = null;
    });
    try {
      final bridge = await ref.read(pluginControllerProvider.notifier).bridgeFor(widget.plugin.key);
      if (!mounted) return;
      final ok = await BrowserTransport.instance.openInteractiveBrowser(
        context: context,
        plugin: widget.plugin,
        bridge: bridge,
        initialUrl: loginUrl,
        mode: BrowserSessionMode.login,
        requiredCookies: m.account?.requiredCookies ?? const [],
      );
      if (ok && mounted) {
        await ref.read(pluginControllerProvider.notifier).checkAccount(widget.plugin.key, force: true);
        if (!mounted) return;
        await _refresh();
        if (mounted) setState(() => _statusMsg = '已从内置浏览器同步 Cookie 与 User-Agent');
      }
    } catch (e) {
      if (mounted) setState(() => _statusMsg = '打开浏览器失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _doLogout() async {
    setState(() {
      _busy = true;
      _statusMsg = null;
    });
    try {
      await ref.read(pluginControllerProvider.notifier).logout(widget.plugin.key);
      if (!mounted) return;
      await _refresh();
      if (mounted) setState(() => _statusMsg = '已退出并清空该插件全部登录态与凭据');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final accType = widget.plugin.manifest.account?.type;
    final supportsPassword =
        accType == PluginAccountType.password || widget.plugin.manifest.capabilities.login;
    final loggedIn = _account?.loggedIn == true;
    final statusColor = loggedIn
        ? (LiquidTokens.isDark(context) ? LiquidTokens.successDark : LiquidTokens.successLight)
        : LiquidTokens.muted(context);

    return PluginSheetScaffold(
      title: '${widget.plugin.manifest.name} · 站点账号',
      bodyPadding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LiquidSolidCard(
              borderRadius: 14,
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: statusColor,
                          shape: BoxShape.circle,
                          boxShadow: loggedIn
                              ? [BoxShadow(color: statusColor.withValues(alpha: 0.5), blurRadius: 6)]
                              : null,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          loggedIn ? '已登录 · ${_account!.username}' : '未登录 · 游客模式',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: loggedIn ? statusColor : LiquidTokens.ink(context),
                          ),
                        ),
                      ),
                      PluginBadgePill(
                        label: '${_cookieNames.length} Cookie',
                        compact: true,
                        tint: _cookieNames.isNotEmpty ? LiquidTokens.accentStrong(context) : null,
                      ),
                    ],
                  ),
                  if (widget.plugin.manifest.domains.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 5,
                      children: [
                        for (final domain in widget.plugin.manifest.domains.take(4))
                          PluginBadgePill(
                            label: domain,
                            icon: CupertinoIcons.globe,
                            compact: true,
                          ),
                      ],
                    ),
                  ],
                  if (_cookieNames.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      '已存键：${_cookieNames.join(', ')}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: LiquidTokens.muted(context),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (widget.plugin.manifest.homepage.isNotEmpty ||
                widget.plugin.manifest.domains.isNotEmpty) ...[
              const SizedBox(height: 14),
              CupertinoButton(
                color: LiquidTokens.scene(context),
                borderRadius: BorderRadius.circular(12),
                padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 14),
                onPressed: _busy ? null : _openWebViewLogin,
                child: const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(CupertinoIcons.compass, size: 16, color: CupertinoColors.white),
                    SizedBox(width: 7),
                    Flexible(
                      child: Text(
                        '内置网页登录 / 过盾（自动同步 Cookie & UA）',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: CupertinoColors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (supportsPassword) ...[
              const SizedBox(height: 16),
              Text(
                '账号密码登录',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: LiquidTokens.muted(context),
                ),
              ),
              const SizedBox(height: 8),
              CupertinoTextField(
                controller: _userCtrl,
                placeholder: '用户名 / 邮箱',
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: LiquidTokens.elevated(context),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: LiquidTokens.separator(context), width: 0.8),
                ),
              ),
              const SizedBox(height: 8),
              CupertinoTextField(
                controller: _passCtrl,
                placeholder: '密码',
                obscureText: true,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: LiquidTokens.elevated(context),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: LiquidTokens.separator(context), width: 0.8),
                ),
              ),
              const SizedBox(height: 10),
              CupertinoButton(
                color: LiquidTokens.accentSoft(context),
                borderRadius: BorderRadius.circular(10),
                padding: const EdgeInsets.symmetric(vertical: 10),
                onPressed: _busy ? null : _doPasswordLogin,
                child: Text(
                  '登录并加密保存',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: LiquidTokens.accentStrong(context),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            Text(
              '手动导入 Cookie（安全加密托管）',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: LiquidTokens.muted(context),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '粘贴浏览器请求头中的 Cookie 字符串（如 key1=val1; key2=val2）。导出或 LAN 同步时强制剥离。',
              style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(context)),
            ),
            const SizedBox(height: 8),
            CupertinoTextField(
              controller: _cookieCtrl,
              placeholder: 'a=1; b=2; cf_clearance=...',
              maxLines: 3,
              minLines: 2,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: LiquidTokens.elevated(context),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: LiquidTokens.separator(context), width: 0.8),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: CupertinoButton.filled(
                    borderRadius: BorderRadius.circular(10),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    onPressed: _busy ? null : _doImportCookies,
                    child: const Text('导入 Cookie', style: TextStyle(fontSize: 13.5)),
                  ),
                ),
                const SizedBox(width: 10),
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  borderRadius: BorderRadius.circular(10),
                  color: (LiquidTokens.isDark(context)
                          ? LiquidTokens.dangerDark
                          : LiquidTokens.dangerLight)
                      .withValues(alpha: 0.13),
                  onPressed: _busy ? null : _doLogout,
                  child: Text(
                    '退出清零',
                    style: TextStyle(
                      color: LiquidTokens.isDark(context)
                          ? LiquidTokens.dangerDark
                          : LiquidTokens.dangerLight,
                      fontWeight: FontWeight.w600,
                      fontSize: 13.5,
                    ),
                  ),
                ),
              ],
            ),
            if (_statusMsg != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                decoration: BoxDecoration(
                  color: LiquidTokens.accentSoft(context),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  _statusMsg!,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: LiquidTokens.accentStrong(context),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

Future<void> showPluginSettingsSheet(
  BuildContext context,
  WidgetRef ref,
  InstalledPluginRecord plugin,
) async {
  await showAdaptiveSheet<void>(
    context: context,
    maxWidth: 480,
    builder: (ctx) => _PluginSettingsSheet(plugin: plugin),
  );
}

class PluginCoverDurationBadge extends StatelessWidget {
  final String duration;

  const PluginCoverDurationBadge({
    super.key,
    required this.duration,
  });

  @override
  Widget build(BuildContext context) {
    final text = duration.trim();
    if (text.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xB8000000),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          height: 1.2,
          color: CupertinoColors.white,
          fontFeatures: [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

class _PluginSettingsSheet extends ConsumerStatefulWidget {
  final InstalledPluginRecord plugin;

  const _PluginSettingsSheet({required this.plugin});

  @override
  ConsumerState<_PluginSettingsSheet> createState() => _PluginSettingsSheetState();
}

class _PluginSettingsSheetState extends ConsumerState<_PluginSettingsSheet> {
  late Map<String, dynamic> _values;
  final Map<String, TextEditingController> _textCtrls = {};

  @override
  void initState() {
    super.initState();
    final saved = ref.read(pluginControllerProvider.notifier).settingsFor(widget.plugin.key);
    _values = Map<String, dynamic>.from(saved);
    for (final s in widget.plugin.manifest.settings) {
      if (!_values.containsKey(s.key) && s.defaultValue != null) {
        _values[s.key] = s.defaultValue;
      }
      if (s.type == 'text') {
        _textCtrls[s.key] = TextEditingController(text: _values[s.key]?.toString() ?? '');
      }
    }
  }

  @override
  void dispose() {
    for (final c in _textCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    for (final e in _textCtrls.entries) {
      _values[e.key] = e.value.text;
    }
    await ref.read(pluginControllerProvider.notifier).savePluginSettings(
          widget.plugin.key,
          _values,
        );
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.plugin.manifest.settings;
    return PluginSheetScaffold(
      title: '${widget.plugin.manifest.name} · 设置',
      showHeader: false,
      bodyPadding: const EdgeInsets.fromLTRB(18, 10, 18, 14),
      footer: settings.isEmpty
          ? null
          : CupertinoButton.filled(
              borderRadius: BorderRadius.circular(10),
              padding: const EdgeInsets.symmetric(vertical: 10),
              onPressed: _save,
              child: const Text('保存设置', style: TextStyle(fontSize: 14)),
            ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${widget.plugin.manifest.name} · 设置',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: LiquidTokens.ink(context),
                    ),
                  ),
                ),
                CupertinoButton(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(30, 30),
                  onPressed: () => Navigator.of(context).pop(),
                  child: Icon(
                    CupertinoIcons.xmark_circle_fill,
                    size: 22,
                    color: LiquidTokens.muted(context).withValues(alpha: 0.72),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (settings.isEmpty)
              const PluginEmptyStateView(
                icon: CupertinoIcons.slider_horizontal_3,
                title: '暂无可配置项',
                description: '此插件未声明额外设置项。',
                padding: EdgeInsets.symmetric(vertical: 28, horizontal: 16),
              )
            else
              for (var i = 0; i < settings.length; i++) ...[
                if (i > 0) const SizedBox(height: 10),
                Builder(
                  builder: (ctx) {
                    final def = settings[i];
                    if (def.type == 'switch') {
                      return LiquidSolidCard(
                        borderRadius: 12,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    def.label,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      color: LiquidTokens.ink(ctx),
                                    ),
                                  ),
                                  if (def.description.isNotEmpty) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      def.description,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: LiquidTokens.muted(ctx),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                            CupertinoSwitch(
                              value: _values[def.key] == true,
                              onChanged: (v) => setState(() => _values[def.key] = v),
                            ),
                          ],
                        ),
                      );
                    }
                    if (def.type == 'select') {
                      return LiquidSolidCard(
                        borderRadius: 12,
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              def.label,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: LiquidTokens.ink(ctx),
                              ),
                            ),
                            if (def.description.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                def.description,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: LiquidTokens.muted(ctx),
                                ),
                              ),
                            ],
                            const SizedBox(height: 9),
                            Wrap(
                              spacing: 8,
                              runSpacing: 7,
                              children: [
                                for (final opt in def.options)
                                  _buildFilterSheetChoiceChip(
                                    context: ctx,
                                    label: opt.label,
                                    selected: _values[def.key]?.toString() == opt.value,
                                    maxTextWidth: 260,
                                    onTap: () => setState(() => _values[def.key] = opt.value),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      );
                    }
                    return LiquidSolidCard(
                      borderRadius: 12,
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            def.label,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: LiquidTokens.ink(ctx),
                            ),
                          ),
                          const SizedBox(height: 8),
                          CupertinoTextField(
                            controller: _textCtrls[def.key],
                            obscureText: def.secret,
                            placeholder: def.description,
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                            decoration: BoxDecoration(
                              color: LiquidTokens.elevated(ctx),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: LiquidTokens.separator(ctx),
                                width: 0.8,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ],
          ],
        ),
      ),
    );
  }
}

/// Filter dimension descriptor shared by `PluginBrowseScreen` and the
/// adaptive single/multi filter picker sheets.
class PluginFilterGroupData {
  final String key;
  final String label;
  final String selectedValue;
  final String defaultValue;
  final List<PluginOptionChoice> choices;
  final bool loading;

  const PluginFilterGroupData({
    required this.key,
    required this.label,
    required this.selectedValue,
    required this.defaultValue,
    required this.choices,
    this.loading = false,
  });
}

Future<String?> showPluginSingleFilterSheet({
  required BuildContext context,
  required String title,
  required List<PluginOptionChoice> choices,
  required String selectedValue,
}) {
  return showAdaptiveSheet<String>(
    context: context,
    maxWidth: 520,
    builder: (ctx) => _PluginSingleFilterSheet(
      title: title,
      choices: choices,
      selectedValue: selectedValue,
    ),
  );
}

class _PluginSingleFilterSheet extends StatefulWidget {
  final String title;
  final List<PluginOptionChoice> choices;
  final String selectedValue;

  const _PluginSingleFilterSheet({
    required this.title,
    required this.choices,
    required this.selectedValue,
  });

  @override
  State<_PluginSingleFilterSheet> createState() => _PluginSingleFilterSheetState();
}

class _PluginSingleFilterSheetState extends State<_PluginSingleFilterSheet> {
  final TextEditingController _filterCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _filterCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final showSearch = widget.choices.length >= 16;
    final filtered = _query.isEmpty
        ? widget.choices
        : widget.choices
            .where((c) => c.label.toLowerCase().contains(_query))
            .toList(growable: false);

    return PluginSheetScaffold(
      title: '${widget.title} (${widget.choices.length})',
      bodyPadding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showSearch) ...[
            CupertinoSearchTextField(
              controller: _filterCtrl,
              placeholder: '筛选${widget.title}…',
              onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
              onSuffixTap: () {
                _filterCtrl.clear();
                setState(() => _query = '');
              },
            ),
            const SizedBox(height: 12),
          ],
          Flexible(
            child: SingleChildScrollView(
              child: filtered.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28),
                      child: Center(
                        child: Text(
                          '无匹配选项',
                          style: TextStyle(
                            fontSize: 13.5,
                            color: LiquidTokens.muted(context),
                          ),
                        ),
                      ),
                    )
                  : LayoutBuilder(
                      builder: (ctx, constraints) {
                        final maxChipTextW = math.max(40.0, constraints.maxWidth - 40);
                        return Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final choice in filtered)
                              _buildFilterSheetChoiceChip(
                                context: ctx,
                                label: choice.label,
                                selected: choice.value == widget.selectedValue,
                                maxTextWidth: maxChipTextW,
                                onTap: () => Navigator.of(ctx).pop(choice.value),
                              ),
                          ],
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

Future<Map<String, String>?> showPluginMultiFilterSheet({
  required BuildContext context,
  required List<PluginFilterGroupData> groups,
  ValueListenable<List<PluginFilterGroupData>>? groupsListenable,
  String title = '筛选条件',
}) {
  return showAdaptiveSheet<Map<String, String>>(
    context: context,
    maxWidth: 540,
    builder: (ctx) => _PluginMultiFilterSheet(
      title: title,
      groups: groups,
      groupsListenable: groupsListenable,
    ),
  );
}

class _PluginMultiFilterSheet extends StatefulWidget {
  final String title;
  final List<PluginFilterGroupData> groups;
  final ValueListenable<List<PluginFilterGroupData>>? groupsListenable;

  const _PluginMultiFilterSheet({
    required this.title,
    required this.groups,
    this.groupsListenable,
  });

  @override
  State<_PluginMultiFilterSheet> createState() => _PluginMultiFilterSheetState();
}

class _PluginMultiFilterSheetState extends State<_PluginMultiFilterSheet> {
  final TextEditingController _filterCtrl = TextEditingController();
  late final Map<String, String> _draft;
  String _query = '';

  @override
  void initState() {
    super.initState();
    final initial = widget.groupsListenable?.value ?? widget.groups;
    _draft = {
      for (final g in initial) g.key: g.selectedValue,
    };
  }

  @override
  void dispose() {
    _filterCtrl.dispose();
    super.dispose();
  }

  void _ensureDraftDefaults(List<PluginFilterGroupData> groups) {
    for (final g in groups) {
      _draft.putIfAbsent(g.key, () => g.selectedValue);
    }
  }

  String _draftLabelFor(PluginFilterGroupData group) {
    final val = _draft[group.key] ?? group.defaultValue;
    final found = group.choices.where((c) => c.value == val).firstOrNull;
    if (found != null && found.label.isNotEmpty) return found.label;
    if (val.isNotEmpty) return val;
    return '默认';
  }

  Widget _buildSheetBody(BuildContext context, List<PluginFilterGroupData> currentGroups) {
    _ensureDraftDefaults(currentGroups);
    final totalChoices = currentGroups.fold<int>(0, (sum, g) => sum + g.choices.length);
    final showSearch = totalChoices >= 24 || currentGroups.any((g) => g.choices.length >= 16);
    final modifiedCount = currentGroups.where((g) => _draft[g.key] != g.defaultValue).length;
    final hasNonDefault = modifiedCount > 0;

    final visibleGroups = <({PluginFilterGroupData group, List<PluginOptionChoice> choices})>[];
    for (final g in currentGroups) {
      final filtered = _query.isEmpty
          ? g.choices
          : g.choices.where((c) => c.label.toLowerCase().contains(_query)).toList(growable: false);
      if (_query.isNotEmpty && filtered.isEmpty) continue;
      visibleGroups.add((group: g, choices: filtered));
    }

    return PluginSheetScaffold(
      title: widget.title,
      subtitle: hasNonDefault ? '已调整 $modifiedCount 项筛选条件' : '共 ${currentGroups.length} 组筛选维度',
      bodyPadding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
      footer: Row(
        children: [
          MouseRegion(
            cursor: hasNonDefault ? SystemMouseCursors.click : SystemMouseCursors.basic,
            child: CupertinoButton(
              key: const ValueKey('plugin_multi_filter_sheet_reset_btn'),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              minimumSize: Size.zero,
              color: LiquidTokens.elevated(context),
              borderRadius: BorderRadius.circular(10),
              onPressed: hasNonDefault
                  ? () {
                      setState(() {
                        for (final g in currentGroups) {
                          _draft[g.key] = g.defaultValue;
                        }
                      });
                    }
                  : null,
              child: Text(
                '重置',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: hasNonDefault
                      ? LiquidTokens.ink(context)
                      : LiquidTokens.muted(context).withValues(alpha: 0.55),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: CupertinoButton(
                key: const ValueKey('plugin_multi_filter_sheet_apply_btn'),
                padding: const EdgeInsets.symmetric(vertical: 10),
                minimumSize: Size.zero,
                color: LiquidTokens.scene(context),
                borderRadius: BorderRadius.circular(10),
                onPressed: () =>
                    Navigator.of(context).pop(Map<String, String>.from(_draft)),
                child: const Text(
                  '应用',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: CupertinoColors.white,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showSearch) ...[
            CupertinoSearchTextField(
              controller: _filterCtrl,
              placeholder: '搜索选项…',
              onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
              onSuffixTap: () {
                _filterCtrl.clear();
                setState(() => _query = '');
              },
            ),
            const SizedBox(height: 12),
          ],
          Flexible(
            child: SingleChildScrollView(
              child: visibleGroups.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28),
                      child: Center(
                        child: Text(
                          '无匹配选项',
                          style: TextStyle(
                            fontSize: 13.5,
                            color: LiquidTokens.muted(context),
                          ),
                        ),
                      ),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (int i = 0; i < visibleGroups.length; i++) ...[
                          if (i > 0) const SizedBox(height: 16),
                          Builder(
                            builder: (ctx) {
                              final g = visibleGroups[i].group;
                              final choices = visibleGroups[i].choices;
                              final currentLabel = _draftLabelFor(g);
                              final isChanged = _draft[g.key] != g.defaultValue;
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Row(
                                    children: [
                                      Text(
                                        g.label,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                          color: LiquidTokens.ink(ctx),
                                        ),
                                      ),
                                      if (g.loading) ...[
                                        const SizedBox(width: 6),
                                        const CupertinoActivityIndicator(radius: 6.5),
                                      ],
                                      const Spacer(),
                                      ConstrainedBox(
                                        constraints: const BoxConstraints(maxWidth: 160),
                                        child: PluginBadgePill(
                                          label: currentLabel,
                                          compact: true,
                                          tint: isChanged ? LiquidTokens.accentStrong(ctx) : null,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 9),
                                  LayoutBuilder(
                                    builder: (wrapCtx, constraints) {
                                      final maxChipTextW =
                                          math.max(40.0, constraints.maxWidth - 40);
                                      return Wrap(
                                        spacing: 8,
                                        runSpacing: 8,
                                        children: [
                                          for (final choice in choices)
                                            _buildFilterSheetChoiceChip(
                                              context: wrapCtx,
                                              label: choice.label,
                                              selected: _draft[g.key] == choice.value,
                                              maxTextWidth: maxChipTextW,
                                              onTap: () =>
                                                  setState(() => _draft[g.key] = choice.value),
                                            ),
                                        ],
                                      );
                                    },
                                  ),
                                ],
                              );
                            },
                          ),
                        ],
                        const SizedBox(height: 6),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final listenable = widget.groupsListenable;
    if (listenable == null) {
      return _buildSheetBody(context, widget.groups);
    }
    return ValueListenableBuilder<List<PluginFilterGroupData>>(
      valueListenable: listenable,
      builder: (ctx, latestGroups, _) => _buildSheetBody(ctx, latestGroups),
    );
  }
}

Widget _buildFilterSheetChoiceChip({
  required BuildContext context,
  required String label,
  required bool selected,
  required double maxTextWidth,
  required VoidCallback onTap,
}) {
  return MouseRegion(
    cursor: SystemMouseCursors.click,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? LiquidTokens.scene(context) : LiquidTokens.elevated(context),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected
                ? LiquidTokens.accentStrong(context).withValues(alpha: 0.25)
                : LiquidTokens.separator(context),
            width: 0.7,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (selected) ...[
              const Icon(
                CupertinoIcons.checkmark_alt,
                size: 13,
                color: CupertinoColors.white,
              ),
              const SizedBox(width: 4),
            ],
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxTextWidth),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? CupertinoColors.white : LiquidTokens.ink(context),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

String pluginBrowseLayoutLabel(PluginBrowseLayout layout) => switch (layout) {
      PluginBrowseLayout.grid => '网格',
      PluginBrowseLayout.list => '列表',
      PluginBrowseLayout.timeline => '信息流',
      PluginBrowseLayout.shortVideo => '短视频',
      PluginBrowseLayout.masonry => '瀑布流',
    };

IconData pluginBrowseLayoutIcon(PluginBrowseLayout layout) => switch (layout) {
      PluginBrowseLayout.grid => CupertinoIcons.square_grid_2x2,
      PluginBrowseLayout.list => CupertinoIcons.list_bullet,
      PluginBrowseLayout.timeline => CupertinoIcons.news,
      PluginBrowseLayout.shortVideo => CupertinoIcons.play_rectangle,
      PluginBrowseLayout.masonry => CupertinoIcons.rectangle_3_offgrid,
    };

String formatPluginRelativeTime(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return '';
  final dt = DateTime.tryParse(s);
  if (dt == null) return s;
  final now = DateTime.now();
  final diff = now.difference(dt.toLocal());
  if (diff.isNegative) {
    return '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
  }
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inHours < 1) return '${diff.inMinutes}分钟前';
  if (diff.inDays < 1) return '${diff.inHours}小时前';
  if (diff.inDays < 7) return '${diff.inDays}天前';
  return '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
}

String pluginBrowseLayoutDescription(PluginBrowseLayout layout) => switch (layout) {
      PluginBrowseLayout.grid => '整齐均衡的封面矩阵，高效浏览',
      PluginBrowseLayout.list => '左图右文精排列表，适合阅读简介与标签',
      PluginBrowseLayout.timeline => '社交图文流，多图拼图与视频原地播放',
      PluginBrowseLayout.shortVideo => '全屏竖屏上下滑，沉浸自动播放',
      PluginBrowseLayout.masonry => '无界画廊瀑布流，保留原图自然比例',
    };

Future<({PluginBrowseLayout? layout, bool resetToDefault})?> showPluginLayoutPickerSheet(
  BuildContext context, {
  required List<PluginBrowseLayout> supported,
  required PluginBrowseLayout active,
  required PluginBrowseLayout defaultLayout,
  required bool hasUserOverride,
}) async {
  return showAdaptiveSheet<({PluginBrowseLayout? layout, bool resetToDefault})>(
    context: context,
    maxWidth: 420,
    builder: (ctx) {
      return PluginSheetScaffold(
        title: '切换浏览布局',
        subtitle: '切换后保留当前已加载内容，不重新请求',
        bodyPadding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        footer: hasUserOverride
            ? CupertinoButton(
                key: const ValueKey('plugin_layout_picker_reset_btn'),
                padding: const EdgeInsets.symmetric(vertical: 8),
                minimumSize: Size.zero,
                color: LiquidTokens.accentSoft(ctx),
                borderRadius: BorderRadius.circular(10),
                onPressed: () =>
                    Navigator.of(ctx).pop((layout: null, resetToDefault: true)),
                child: Text(
                  '恢复插件默认（${pluginBrowseLayoutLabel(defaultLayout)}）',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: LiquidTokens.accentStrong(ctx),
                  ),
                ),
              )
            : null,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < supported.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                Builder(
                  builder: (itemCtx) {
                    final layout = supported[i];
                    final isSelected = layout == active;
                    final isDefault = layout == defaultLayout;
                    return MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => Navigator.of(itemCtx)
                            .pop((layout: layout, resetToDefault: false)),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 140),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? LiquidTokens.accentSoft(itemCtx)
                                : LiquidTokens.elevated(itemCtx).withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(
                              color: isSelected
                                  ? LiquidTokens.accent(itemCtx).withValues(alpha: 0.28)
                                  : LiquidTokens.separator(itemCtx),
                              width: isSelected ? 0.9 : 0.7,
                            ),
                          ),
                          child: Row(
                            children: [
                              PluginLayoutWireframeIcon(
                                layout: layout,
                                active: isSelected,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Text(
                                          pluginBrowseLayoutLabel(layout),
                                          style: TextStyle(
                                            fontSize: 14.5,
                                            fontWeight: FontWeight.w700,
                                            color: isSelected
                                                ? LiquidTokens.accentStrong(itemCtx)
                                                : LiquidTokens.ink(itemCtx),
                                          ),
                                        ),
                                        if (isDefault) ...[
                                          const SizedBox(width: 6),
                                          PluginBadgePill(
                                            label: '默认',
                                            compact: true,
                                            tint: isSelected
                                                ? LiquidTokens.accentStrong(itemCtx)
                                                : null,
                                          ),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 2.5),
                                    Text(
                                      pluginBrowseLayoutDescription(layout),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: LiquidTokens.muted(itemCtx),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Icon(
                                isSelected
                                    ? CupertinoIcons.check_mark_circled_solid
                                    : CupertinoIcons.chevron_right,
                                size: isSelected ? 18 : 14,
                                color: isSelected
                                    ? LiquidTokens.accentStrong(itemCtx)
                                    : LiquidTokens.muted(itemCtx).withValues(alpha: 0.45),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      );
    },
  );
}

Future<void> showPluginCommentsSheet(
  BuildContext context, {
  required String pluginKey,
  required String workId,
  required String title,
}) async {
  await showAdaptiveSheet<void>(
    context: context,
    maxWidth: 540,
    builder: (ctx) => _PluginCommentsSheet(
      pluginKey: pluginKey,
      workId: workId,
      title: title,
    ),
  );
}

class _PluginCommentsSheet extends ConsumerStatefulWidget {
  final String pluginKey;
  final String workId;
  final String title;

  const _PluginCommentsSheet({
    required this.pluginKey,
    required this.workId,
    required this.title,
  });

  @override
  ConsumerState<_PluginCommentsSheet> createState() => _PluginCommentsSheetState();
}

class _PluginCommentsSheetState extends ConsumerState<_PluginCommentsSheet> {
  List<PluginComment> _items = const [];
  int _page = 1;
  String? _cursor;
  int? _total;
  bool _hasNext = false;
  bool _loading = true;
  bool _loadingMore = false;
  Object? _error;
  final Map<String, List<PluginComment>> _replies = {};
  final Set<String> _loadingReplies = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_load(loadMore: false));
    });
  }

  Future<void> _load({required bool loadMore}) async {
    if (loadMore && (_loadingMore || !_hasNext)) return;
    final nextPage = loadMore ? _page + 1 : 1;
    setState(() {
      if (loadMore) {
        _loadingMore = true;
      } else {
        _loading = true;
        _error = null;
      }
    });
    try {
      final res = await ref.read(pluginControllerProvider.notifier).fetchComments(
            widget.pluginKey,
            widget.workId,
            page: nextPage,
            cursor: loadMore ? _cursor : null,
          );
      if (!mounted) return;
      setState(() {
        if (loadMore) {
          final seen = _items.where((e) => e.id.isNotEmpty).map((e) => e.id).toSet();
          final merged = List<PluginComment>.from(_items);
          for (final c in res.items) {
            if (c.id.isNotEmpty && !seen.add(c.id)) continue;
            merged.add(c);
          }
          _items = merged;
        } else {
          _items = res.items;
        }
        _page = nextPage;
        _cursor = res.cursor;
        if (res.total != null) _total = res.total;
        _hasNext = res.hasNext;
        _loading = false;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        if (!loadMore) _error = e;
      });
    }
  }

  Future<void> _loadReplies(String commentId) async {
    if (_loadingReplies.contains(commentId) || _replies.containsKey(commentId)) return;
    setState(() => _loadingReplies.add(commentId));
    try {
      final res = await ref.read(pluginControllerProvider.notifier).fetchComments(
            widget.pluginKey,
            widget.workId,
            parentId: commentId,
          );
      if (!mounted) return;
      setState(() {
        _replies[commentId] = res.items;
        _loadingReplies.remove(commentId);
      });
    } catch (_) {
      if (mounted) setState(() => _loadingReplies.remove(commentId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final headerTitle = _total != null ? '评论 ($_total)' : '评论 (${_items.length})';
    return PluginSheetScaffold(
      title: headerTitle,
      subtitle: widget.title.isNotEmpty ? i18n.td(widget.title) : null,
      fixedHeight: math.min(MediaQuery.sizeOf(context).height * 0.74, 580),
      expandBody: true,
      child: PluginCommentThreadView(
        pluginKey: widget.pluginKey,
        items: _items,
        i18n: i18n,
        loading: _loading,
        loadingMore: _loadingMore,
        hasNext: _hasNext,
        error: _error,
        loadedReplies: _replies,
        loadingReplyIds: _loadingReplies,
        onRetry: () => unawaited(_load(loadMore: false)),
        onLoadMore: () => unawaited(_load(loadMore: true)),
        onLoadReplies: (id) => unawaited(_loadReplies(id)),
        scrollable: true,
      ),
    );
  }
}
