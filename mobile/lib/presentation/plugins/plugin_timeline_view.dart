import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../../plugins/models/plugin_models.dart';
import '../../plugins/providers/plugin_controller.dart';
import '../../plugins/storage/plugin_library_store.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/liquid_glass.dart';
import 'plugin_feed_player_controller.dart';
import 'plugin_lightbox_viewer.dart';
import 'plugin_ui_primitives.dart';
import 'plugin_widgets.dart';
import 'video_player_screen.dart';

/// Reusable inline media carousel for both `timeline` cards and `post` detail.
/// Supports single/multi-photo horizontal swipe + lightbox zoom, and inline
/// video playback via shared [PluginFeedPlayerController] with seamless
/// fullscreen handoff.
class PluginInlineMediaCarousel extends ConsumerStatefulWidget {
  final InstalledPluginRecord plugin;
  final String workId;
  final String title;
  final List<PluginMediaAttachment> attachments;
  final PluginFeedPlayerController playerController;
  final VoidCallback? onOpenDetail;
  final double maxAspect;
  final double minAspect;
  final double borderRadius;

  const PluginInlineMediaCarousel({
    super.key,
    required this.plugin,
    required this.workId,
    required this.title,
    required this.attachments,
    required this.playerController,
    this.onOpenDetail,
    this.maxAspect = 1.9,
    this.minAspect = 0.62,
    this.borderRadius = 12,
  });

  @override
  ConsumerState<PluginInlineMediaCarousel> createState() =>
      _PluginInlineMediaCarouselState();
}

class _PluginInlineMediaCarouselState
    extends ConsumerState<PluginInlineMediaCarousel> {
  late final PageController _pageCtrl;
  int _page = 0;
  bool _carouselHovered = false;
  final Set<String> _privacyRevealedSlots = {};

  @override
  void initState() {
    super.initState();
    _pageCtrl = PageController();
  }

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  String _slotIdFor(int idx, PluginMediaAttachment att) {
    final cid = att.chapterId.isNotEmpty ? att.chapterId : 'v:$idx';
    return '${widget.plugin.key}::${widget.workId}::$cid';
  }

  void _openLightboxAt(int mediaIndex) {
    final imageItems = <PluginLightboxItem>[];
    var targetLightboxIndex = 0;
    for (var i = 0; i < widget.attachments.length; i++) {
      final a = widget.attachments[i];
      if (!a.isImage) continue;
      if (i == mediaIndex) targetLightboxIndex = imageItems.length;
      imageItems.add(
        PluginLightboxItem(
          url: a.fullUrl,
          preview: a.displayPreview,
          title: widget.title,
          alt: a.alt,
          onOpenDetail: widget.onOpenDetail,
        ),
      );
    }
    if (imageItems.isEmpty) return;
    Navigator.of(context, rootNavigator: true).push(
      CupertinoPageRoute(
        fullscreenDialog: true,
        builder: (_) => PluginLightboxViewer(
          pluginKey: widget.plugin.key,
          items: imageItems,
          initialIndex: targetLightboxIndex,
        ),
      ),
    );
  }

  void _playInlineVideo(int idx, PluginMediaAttachment att) {
    final slotId = _slotIdFor(idx, att);
    final epId = att.chapterId.isNotEmpty ? att.chapterId : widget.workId;
    final ctrl = ref.read(pluginControllerProvider.notifier);
    unawaited(
      widget.playerController.activate(
        slotId: slotId,
        controller: ctrl,
        plugin: widget.plugin,
        workId: widget.workId,
        episodeId: epId,
        loop: false,
        autoPlay: true,
      ),
    );
  }

  void _openFullscreenVideo(int idx, PluginMediaAttachment att) {
    final slotId = _slotIdFor(idx, att);
    final posSec = widget.playerController.isSlotActive(slotId)
        ? widget.playerController.position.inSeconds
        : 0;
    final epId = att.chapterId.isNotEmpty ? att.chapterId : widget.workId;
    unawaited(widget.playerController.stop());
    Navigator.of(context, rootNavigator: true).push(
      CupertinoPageRoute(
        builder: (_) => VideoPlayerScreen(
          pluginKey: widget.plugin.key,
          workId: widget.workId,
          episodeId: epId,
          title: widget.title,
          coverUrl: att.displayPreview,
          initialPositionSeconds: posSec,
          episodes: [
            PluginChapter(
              id: epId,
              title: widget.title.isNotEmpty ? widget.title : '视频',
              mediaType: PluginMediaType.video,
            ),
          ],
          isLive: widget.plugin.manifest.category.trim().toLowerCase() == 'live',
        ),
      ),
    );
  }

  String _formatDuration(Duration d) {
    final total = d.inSeconds < 0 ? 0 : d.inSeconds;
    final m = total ~/ 60;
    final s = total % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  Widget _buildImageTile(int idx, PluginMediaAttachment att) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        key: ValueKey('timeline_collage_item_$idx'),
        onTap: () => _openLightboxAt(idx),
        child: Stack(
          fit: StackFit.expand,
          children: [
            PluginCoverImage(
              pluginKey: widget.plugin.key,
              url: att.displayPreview,
              fallbackUrls: att.fullUrl != att.displayPreview && att.fullUrl.isNotEmpty
                  ? [att.fullUrl]
                  : const [],
              borderRadius: 0,
              fit: BoxFit.cover,
              allowPreview: true,
            ),
            if (att.blurred)
              const Positioned(
                left: 8,
                bottom: 8,
                child: PluginBadgePill(
                  label: '预览',
                  icon: CupertinoIcons.lock_fill,
                  compact: true,
                  darkOverlay: true,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCollageGrid(List<PluginMediaAttachment> attachments) {
    const gap = 3.0;
    final count = attachments.length;
    final double aspect = switch (count) {
      2 => 1.55,
      3 => 1.42,
      _ => 1.25,
    };

    Widget grid;
    if (count == 2) {
      grid = Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: _buildImageTile(0, attachments[0])),
          const SizedBox(width: gap),
          Expanded(child: _buildImageTile(1, attachments[1])),
        ],
      );
    } else if (count == 3) {
      grid = Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(flex: 13, child: _buildImageTile(0, attachments[0])),
          const SizedBox(width: gap),
          Expanded(
            flex: 10,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _buildImageTile(1, attachments[1])),
                const SizedBox(height: gap),
                Expanded(child: _buildImageTile(2, attachments[2])),
              ],
            ),
          ),
        ],
      );
    } else {
      grid = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _buildImageTile(0, attachments[0])),
                const SizedBox(width: gap),
                Expanded(child: _buildImageTile(1, attachments[1])),
              ],
            ),
          ),
          const SizedBox(height: gap),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _buildImageTile(2, attachments[2])),
                const SizedBox(width: gap),
                Expanded(child: _buildImageTile(3, attachments[3])),
              ],
            ),
          ),
        ],
      );
    }

    return ClipRRect(
      key: const ValueKey('timeline_collage_grid'),
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: AspectRatio(
        aspectRatio: aspect,
        child: grid,
      ),
    );
  }

  Widget _buildMediaSlide(
    BuildContext context,
    int idx,
    PluginMediaAttachment att,
    CoverPrivacyMode privacy,
  ) {
    if (!att.isVideo) {
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: () => _openLightboxAt(idx),
          child: Stack(
            fit: StackFit.expand,
            children: [
              PluginCoverImage(
                pluginKey: widget.plugin.key,
                url: att.displayPreview,
                fallbackUrls: att.fullUrl != att.displayPreview && att.fullUrl.isNotEmpty
                    ? [att.fullUrl]
                    : const [],
                borderRadius: 0,
                fit: BoxFit.cover,
                allowPreview: true,
              ),
              if (att.blurred)
                Positioned(
                  left: 10,
                  bottom: 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0xB3000000),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(CupertinoIcons.lock_fill, size: 11, color: CupertinoColors.white),
                        SizedBox(width: 4),
                        Text(
                          '预览',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: CupertinoColors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    final slotId = _slotIdFor(idx, att);
    final isPrivacyGuarded =
        privacy != CoverPrivacyMode.show && !_privacyRevealedSlots.contains(slotId);

    return ListenableBuilder(
      listenable: widget.playerController,
      builder: (ctx, _) {
        final isActive = widget.playerController.isSlotActive(slotId);
        final vc = widget.playerController.videoController;

        if (isActive && !isPrivacyGuarded) {
          final loading = widget.playerController.loading;
          final err = widget.playerController.error;
          final playing = widget.playerController.playing;
          final muted = widget.playerController.muted;
          final pos = widget.playerController.position;
          final dur = widget.playerController.duration;
          final fraction = dur.inMilliseconds > 0
              ? (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0)
              : 0.0;

          return Container(
            color: CupertinoColors.black,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (vc != null)
                  Video(
                    controller: vc,
                    controls: NoVideoControls,
                    fit: BoxFit.contain,
                  )
                else if (att.displayPreview.isNotEmpty)
                  PluginCoverImage(
                    pluginKey: widget.plugin.key,
                    url: att.displayPreview,
                    borderRadius: 0,
                    fit: BoxFit.cover,
                    allowPreview: false,
                  ),
                GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: () => unawaited(widget.playerController.togglePlayPause()),
                  child: Center(
                    child: loading
                        ? const CupertinoActivityIndicator(
                            radius: 13,
                            color: CupertinoColors.white,
                          )
                        : err != null
                            ? Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xCC000000),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      err,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: CupertinoColors.white,
                                        fontSize: 12,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    CupertinoButton(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 4,
                                      ),
                                      minimumSize: Size.zero,
                                      color: CupertinoColors.white.withValues(alpha: 0.2),
                                      onPressed: () => _playInlineVideo(idx, att),
                                      child: const Text(
                                        '重试',
                                        style: TextStyle(
                                          color: CupertinoColors.white,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            : (!playing
                                ? Container(
                                    width: 48,
                                    height: 48,
                                    decoration: const BoxDecoration(
                                      color: Color(0x88000000),
                                      shape: BoxShape.circle,
                                    ),
                                    child: const Icon(
                                      CupertinoIcons.play_fill,
                                      color: CupertinoColors.white,
                                      size: 22,
                                    ),
                                  )
                                : const SizedBox.shrink()),
                  ),
                ),
                const PluginCoverScrim(height: 56, bottomAlpha: 0.72),
                Positioned(
                  left: 10,
                  right: 10,
                  bottom: 8,
                  child: Row(
                    children: [
                      if (dur > Duration.zero) ...[
                        Text(
                          '${_formatDuration(pos)} / ${_formatDuration(dur)}',
                          style: const TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: CupertinoColors.white,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: LayoutBuilder(
                          builder: (_, barConstraints) {
                            void seekAt(double dx) {
                              if (dur.inMilliseconds <= 0 || barConstraints.maxWidth <= 0) return;
                              final ratio = (dx / barConstraints.maxWidth).clamp(0.0, 1.0);
                              final target = Duration(
                                milliseconds: (dur.inMilliseconds * ratio).round(),
                              );
                              unawaited(widget.playerController.seek(target));
                            }

                            return GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTapDown: (d) => seekAt(d.localPosition.dx),
                              onHorizontalDragUpdate: (d) => seekAt(d.localPosition.dx),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 8),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(999),
                                  child: Container(
                                    height: 3.5,
                                    color: CupertinoColors.white.withValues(alpha: 0.30),
                                    alignment: Alignment.centerLeft,
                                    child: FractionallySizedBox(
                                      widthFactor: fraction,
                                      child: Container(color: LiquidTokens.lightIce),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: () => unawaited(widget.playerController.toggleMute()),
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: const Color(0x990F1920),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: CupertinoColors.white.withValues(alpha: 0.22),
                              width: 0.6,
                            ),
                          ),
                          child: Icon(
                            muted
                                ? CupertinoIcons.volume_off
                                : CupertinoIcons.volume_up,
                            size: 14,
                            color: CupertinoColors.white,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        key: ValueKey('timeline_inline_fullscreen_${widget.workId}_$idx'),
                        onTap: () => _openFullscreenVideo(idx, att),
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: const Color(0x990F1920),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: CupertinoColors.white.withValues(alpha: 0.22),
                              width: 0.6,
                            ),
                          ),
                          child: const Icon(
                            CupertinoIcons.fullscreen,
                            size: 14,
                            color: CupertinoColors.white,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }

        // Idle video cover: tap plays inline (after privacy reveal if needed).
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            key: ValueKey('timeline_inline_play_${widget.workId}_$idx'),
            onTap: () {
              if (isPrivacyGuarded) {
                setState(() => _privacyRevealedSlots.add(slotId));
              }
              _playInlineVideo(idx, att);
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                PluginCoverImage(
                  pluginKey: widget.plugin.key,
                  url: att.displayPreview,
                  borderRadius: 0,
                  fit: BoxFit.cover,
                  fallbackIcon: CupertinoIcons.play_rectangle,
                  allowPreview: false,
                ),
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0x99000000),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: CupertinoColors.white.withValues(alpha: 0.3),
                        width: 0.8,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          CupertinoIcons.play_fill,
                          color: CupertinoColors.white,
                          size: 18,
                        ),
                        if (isPrivacyGuarded) ...[
                          const SizedBox(width: 6),
                          const Text(
                            '点击预览播放',
                            style: TextStyle(
                              color: CupertinoColors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (att.duration.isNotEmpty)
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: PluginCoverDurationBadge(duration: att.duration),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final attachments = widget.attachments;
    if (attachments.isEmpty) return const SizedBox.shrink();

    // Adaptive social collage grid for 2..4 pure image posts.
    if (attachments.length >= 2 &&
        attachments.length <= 4 &&
        attachments.every((a) => a.isImage)) {
      return _buildCollageGrid(attachments);
    }

    final privacy = ref.watch(
      hybridControllerProvider.select((s) => s.settings.coverPrivacyMode),
    );
    final firstAspect = attachments.first.aspect ??
        (attachments.first.isVideo ? (16 / 9) : 1.2);
    final clampedAspect = firstAspect.clamp(widget.minAspect, widget.maxAspect);
    final desktop = isDesktopLayout(context);

    return MouseRegion(
      onEnter: desktop ? (_) => setState(() => _carouselHovered = true) : null,
      onExit: desktop ? (_) => setState(() => _carouselHovered = false) : null,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        child: AspectRatio(
          aspectRatio: clampedAspect,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (attachments.length == 1)
                _buildMediaSlide(context, 0, attachments.first, privacy)
              else
                PageView.builder(
                  controller: _pageCtrl,
                  itemCount: attachments.length,
                  onPageChanged: (idx) {
                    // Capture old page BEFORE updating state so swiping away
                    // from an active inline video reliably stops playback.
                    final oldIdx = _page;
                    setState(() => _page = idx);
                    if (oldIdx >= 0 && oldIdx < attachments.length) {
                      final prev = attachments[oldIdx];
                      if (prev.isVideo) {
                        final slot = _slotIdFor(oldIdx, prev);
                        if (widget.playerController.isSlotActive(slot)) {
                          unawaited(widget.playerController.stop());
                        }
                      }
                    }
                  },
                  itemBuilder: (ctx, idx) =>
                      _buildMediaSlide(ctx, idx, attachments[idx], privacy),
                ),
              if (attachments.length > 1) ...[
                Positioned(
                  top: 8,
                  right: 8,
                  child: IgnorePointer(
                    child: PluginBadgePill(
                      label: '${_page + 1}/${attachments.length}',
                      compact: true,
                      darkOverlay: true,
                    ),
                  ),
                ),
                if (desktop && _page > 0)
                  Positioned(
                    left: 8,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: AnimatedOpacity(
                        opacity: _carouselHovered ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 160),
                        child: IgnorePointer(
                          ignoring: !_carouselHovered,
                          child: CupertinoButton(
                            padding: const EdgeInsets.all(7),
                            minimumSize: Size.zero,
                            color: const Color(0x990F1920),
                            borderRadius: BorderRadius.circular(999),
                            onPressed: () => unawaited(
                              _pageCtrl.previousPage(
                                duration: const Duration(milliseconds: 200),
                                curve: Curves.easeOutCubic,
                              ),
                            ),
                            child: const Icon(
                              CupertinoIcons.chevron_left,
                              size: 16,
                              color: CupertinoColors.white,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (desktop && _page < attachments.length - 1)
                  Positioned(
                    right: 8,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: AnimatedOpacity(
                        opacity: _carouselHovered ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 160),
                        child: IgnorePointer(
                          ignoring: !_carouselHovered,
                          child: CupertinoButton(
                            padding: const EdgeInsets.all(7),
                            minimumSize: Size.zero,
                            color: const Color(0x990F1920),
                            borderRadius: BorderRadius.circular(999),
                            onPressed: () => unawaited(
                              _pageCtrl.nextPage(
                                duration: const Duration(milliseconds: 200),
                                curve: Curves.easeOutCubic,
                              ),
                            ),
                            child: const Icon(
                              CupertinoIcons.chevron_right,
                              size: 16,
                              color: CupertinoColors.white,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 8,
                  child: IgnorePointer(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (var i = 0; i < math.min(attachments.length, 9); i++)
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            width: i == _page ? 15 : 5,
                            height: 5,
                            margin: const EdgeInsets.symmetric(horizontal: 2),
                            decoration: BoxDecoration(
                              color: i == _page
                                  ? CupertinoColors.white
                                  : CupertinoColors.white.withValues(alpha: 0.45),
                              borderRadius: BorderRadius.circular(999),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Social timeline card modeled on Pipixia / X 4-hotspot interaction:
/// 1) Author / community header -> author or community filtered stream
/// 2) Body text / blank space -> post detail with full comments
/// 3) Media carousel -> lightbox zoom (images) or inline playback (videos)
/// 4) Bottom bar -> optimistic like, local bookmark, half-screen comment sheet
class PluginTimelineCard extends ConsumerStatefulWidget {
  final InstalledPluginRecord plugin;
  final PluginWorkItem item;
  final PluginFeedDef? activeFeed;
  final PluginFeedPlayerController playerController;
  final bool showMediaBadge;
  final VoidCallback onOpenDetail;
  final ValueChanged<PluginSearchTarget> onOpenSearchTarget;
  final VoidCallback? onRemoveLocalFavorite;

  const PluginTimelineCard({
    super.key,
    required this.plugin,
    required this.item,
    required this.playerController,
    required this.onOpenDetail,
    required this.onOpenSearchTarget,
    this.activeFeed,
    this.showMediaBadge = false,
    this.onRemoveLocalFavorite,
  });

  @override
  ConsumerState<PluginTimelineCard> createState() => _PluginTimelineCardState();
}

class _PluginTimelineCardState extends ConsumerState<PluginTimelineCard> {
  bool _expanded = false;
  bool? _likedOverride;
  bool _likeBusy = false;
  int _likeReqGen = 0;

  @override
  void didUpdateWidget(covariant PluginTimelineCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id ||
        oldWidget.plugin.key != widget.plugin.key) {
      _likeReqGen++;
      _expanded = false;
      _likedOverride = null;
      _likeBusy = false;
    }
  }

  Future<void> _toggleLike() async {
    if (_likeBusy || !widget.plugin.manifest.capabilities.interaction) return;
    final targetPluginKey = widget.plugin.key;
    final targetWorkId = widget.item.id;
    final reqGen = ++_likeReqGen;
    final prev = _likedOverride ?? (widget.item.isLiked == true);
    final next = !prev;
    setState(() {
      _likedOverride = next;
      _likeBusy = true;
    });
    try {
      final res = await ref.read(pluginControllerProvider.notifier).invokeInteraction(
            targetPluginKey,
            workId: targetWorkId,
            type: 'like',
            value: next,
          );
      if (!mounted ||
          widget.plugin.key != targetPluginKey ||
          widget.item.id != targetWorkId ||
          _likeReqGen != reqGen) {
        return;
      }
      if (!res.ok) {
        setState(() {
          _likedOverride = prev;
          _likeBusy = false;
        });
        if (res.message.isNotEmpty) {
          unawaited(
            showCupertinoDialog<void>(
              context: context,
              builder: (ctx) => CupertinoAlertDialog(
                title: const Text('点赞失败'),
                content: Text(res.message),
                actions: [
                  CupertinoDialogAction(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: const Text('确定'),
                  ),
                ],
              ),
            ),
          );
        }
        return;
      }
      setState(() {
        _likedOverride = res.liked ?? next;
        _likeBusy = false;
      });
    } catch (_) {
      if (!mounted ||
          widget.plugin.key != targetPluginKey ||
          widget.item.id != targetWorkId ||
          _likeReqGen != reqGen) {
        return;
      }
      setState(() {
        _likedOverride = prev;
        _likeBusy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final libState = ref.watch(pluginLibraryProvider);
    final item = widget.item;
    final m = widget.plugin.manifest;
    final itemType = resolvePluginWorkMediaType(
      manifest: m,
      preview: item,
      feed: widget.activeFeed,
    );
    final isLocalFav = libState.isFavorite(widget.plugin.key, item.id);
    final isLiked = _likedOverride ?? (item.isLiked == true);
    final authorName = item.effectiveAuthorName;
    final authorHandle = item.author?.handle ?? '';
    final authorAvatar = item.author?.avatar ?? '';
    final timeStr = formatPluginRelativeTime(item.effectivePublishedAt);
    final bodyText = item.effectiveContent.trim();
    final hasSeparateTitle =
        item.title.trim().isNotEmpty &&
        item.title.trim() != authorName &&
        item.title.trim() != bodyText;
    final attachments = item.effectiveMedia;
    final likesText = item.effectiveLikesLabel;
    final commentCount = item.effectiveCommentCount;
    final accentColor = parsePluginColor(m.color, LiquidTokens.accentStrong(context));

    return LiquidSolidCard(
      borderRadius: 16,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Hotspot 1: Author & Community Header
          Row(
            children: [
              Expanded(
                child: MouseRegion(
                  cursor: authorName.isNotEmpty
                      ? SystemMouseCursors.click
                      : SystemMouseCursors.basic,
                  child: GestureDetector(
                    onTap: authorName.isEmpty
                        ? null
                        : () {
                            final target = item.author?.search ??
                                PluginSearchTarget(keyword: authorName);
                            widget.onOpenSearchTarget(target);
                          },
                    child: Row(
                      children: [
                        if (authorAvatar.isNotEmpty)
                          Container(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: LiquidTokens.separator(context),
                                width: 0.8,
                              ),
                            ),
                            child: PluginCoverImage(
                              pluginKey: widget.plugin.key,
                              url: authorAvatar,
                              width: 36,
                              height: 36,
                              borderRadius: 999,
                              fallbackIcon: CupertinoIcons.person_circle,
                              allowPreview: false,
                            ),
                          )
                        else
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: accentColor.withValues(alpha: 0.14),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: accentColor.withValues(alpha: 0.25),
                                width: 0.8,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              authorName.isNotEmpty
                                  ? authorName.characters.first.toUpperCase()
                                  : m.name.characters.first.toUpperCase(),
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: accentColor,
                              ),
                            ),
                          ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      i18n.td(
                                        authorName.isNotEmpty ? authorName : m.name,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                        color: LiquidTokens.ink(context),
                                      ),
                                    ),
                                  ),
                                  if (authorHandle.isNotEmpty) ...[
                                    const SizedBox(width: 5),
                                    Flexible(
                                      child: Text(
                                        authorHandle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: LiquidTokens.muted(context),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              if (timeStr.isNotEmpty)
                                Text(
                                  timeStr,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: LiquidTokens.muted(context),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (item.community.isNotEmpty) ...[
                const SizedBox(width: 6),
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: CupertinoButton(
                    key: ValueKey('timeline_community_${item.id}'),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    minimumSize: Size.zero,
                    color: LiquidTokens.accentSoft(context),
                    borderRadius: BorderRadius.circular(999),
                    onPressed: () {
                      final target = item.communitySearch ??
                          PluginSearchTarget(keyword: item.community);
                      widget.onOpenSearchTarget(target);
                    },
                    child: Text(
                      '# ${i18n.td(item.community)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: LiquidTokens.accentStrong(context),
                      ),
                    ),
                  ),
                ),
              ],
              if (item.locked) ...[
                const SizedBox(width: 6),
                Icon(
                  CupertinoIcons.lock_fill,
                  size: 13.5,
                  color: LiquidTokens.muted(context),
                ),
              ],
              if (widget.showMediaBadge) ...[
                const SizedBox(width: 6),
                PluginMediaTypeBadge(mediaType: itemType, compact: true),
              ],
              if (widget.onRemoveLocalFavorite != null) ...[
                const SizedBox(width: 4),
                CupertinoButton(
                  padding: const EdgeInsets.all(2),
                  minimumSize: const Size(24, 24),
                  onPressed: widget.onRemoveLocalFavorite,
                  child: Icon(
                    CupertinoIcons.xmark_circle_fill,
                    size: 17,
                    color: LiquidTokens.muted(context),
                  ),
                ),
              ],
            ],
          ),

          // Hotspot 2: Title & Body -> Opens Post Detail
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onOpenDetail,
              child: Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (hasSeparateTitle) ...[
                      Text(
                        i18n.td(item.title),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          height: 1.32,
                          color: LiquidTokens.ink(context),
                        ),
                      ),
                      if (bodyText.isNotEmpty) const SizedBox(height: 5),
                    ],
                    if (bodyText.isNotEmpty)
                      LayoutBuilder(
                        builder: (bodyCtx, bodyConstraints) {
                          final displayText = i18n.td(bodyText);
                          final bodyStyle = TextStyle(
                            fontSize: 14,
                            height: 1.52,
                            color: LiquidTokens.ink(bodyCtx),
                          );
                          final tp = TextPainter(
                            text: TextSpan(text: displayText, style: bodyStyle),
                            maxLines: 5,
                            textDirection: Directionality.of(bodyCtx),
                          )..layout(
                              maxWidth: bodyConstraints.maxWidth.isFinite
                                  ? bodyConstraints.maxWidth
                                  : 320,
                            );
                          final exceeds = tp.didExceedMaxLines;
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                displayText,
                                maxLines: _expanded ? null : 5,
                                overflow: _expanded
                                    ? TextOverflow.visible
                                    : TextOverflow.ellipsis,
                                style: bodyStyle,
                              ),
                              if (exceeds || _expanded)
                                Padding(
                                  padding: const EdgeInsets.only(top: 5),
                                  child: GestureDetector(
                                    onTap: () => setState(() => _expanded = !_expanded),
                                    child: Text(
                                      _expanded ? '收起' : '展开全文',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: LiquidTokens.accentStrong(bodyCtx),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    if (item.tags.isNotEmpty) ...[
                      const SizedBox(height: 7),
                      Wrap(
                        spacing: 6,
                        runSpacing: 5,
                        children: [
                          for (final tag in item.tags.take(5))
                            GestureDetector(
                              onTap: () => widget.onOpenSearchTarget(
                                PluginSearchTarget(keyword: tag),
                              ),
                              child: Text(
                                '#${i18n.td(tag)}',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  color: LiquidTokens.accentStrong(context),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),

          // Hotspot 3: Inline Media Carousel (Image Lightbox / Inline Video)
          if (attachments.isNotEmpty) ...[
            PluginInlineMediaCarousel(
              plugin: widget.plugin,
              workId: item.id,
              title: item.title.isNotEmpty ? item.title : bodyText,
              attachments: attachments,
              playerController: widget.playerController,
              onOpenDetail: widget.onOpenDetail,
            ),
            const SizedBox(height: 8),
          ],

          // Hotspot 4: Bottom Interaction Bar
          Container(
            height: 0.5,
            margin: const EdgeInsets.only(bottom: 6),
            color: LiquidTokens.separator(context),
          ),
          Row(
            children: [
              _TimelineActionButton(
                key: ValueKey('timeline_like_${item.id}'),
                icon: isLiked ? CupertinoIcons.heart_fill : CupertinoIcons.heart,
                label: likesText.isNotEmpty ? likesText : (isLiked ? '已赞' : '赞'),
                active: isLiked,
                activeColor: CupertinoColors.systemPink,
                onTap: m.capabilities.interaction ? _toggleLike : null,
              ),
              const SizedBox(width: 12),
              _TimelineActionButton(
                key: ValueKey('timeline_comments_${item.id}'),
                icon: CupertinoIcons.chat_bubble,
                label: commentCount != null ? formatPluginCount(commentCount) : '评论',
                onTap: () {
                  if (m.capabilities.comments) {
                    unawaited(
                      showPluginCommentsSheet(
                        context,
                        pluginKey: widget.plugin.key,
                        workId: item.id,
                        title: item.title,
                      ),
                    );
                  } else {
                    widget.onOpenDetail();
                  }
                },
              ),
              const SizedBox(width: 12),
              _TimelineActionButton(
                key: ValueKey('timeline_fav_${item.id}'),
                icon: isLocalFav ? CupertinoIcons.bookmark_fill : CupertinoIcons.bookmark,
                label: isLocalFav ? '已收藏' : '收藏',
                active: isLocalFav,
                onTap: () => unawaited(
                  ref.read(pluginLibraryProvider.notifier).toggleFavorite(
                        sourceKey: widget.plugin.key,
                        workId: item.id,
                        mediaType: itemType,
                        title: item.title.isNotEmpty ? item.title : bodyText,
                        cover: item.cover.isNotEmpty
                            ? item.cover
                            : (attachments.isNotEmpty ? attachments.first.displayPreview : ''),
                        authors: item.authors.isNotEmpty
                            ? item.authors
                            : (authorName.isNotEmpty ? [authorName] : const []),
                        category: item.category,
                      ),
                ),
              ),
              const Spacer(),
              _TimelineActionButton(
                icon: CupertinoIcons.chevron_right_circle,
                label: '详情',
                onTap: widget.onOpenDetail,
              ),
            ],
          ),

          // Optional Pipixia-style Top Comment quote block
          if (item.topComment != null) ...[
            const SizedBox(height: 8),
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () {
                  if (m.capabilities.comments) {
                    unawaited(
                      showPluginCommentsSheet(
                        context,
                        pluginKey: widget.plugin.key,
                        workId: item.id,
                        title: item.title,
                      ),
                    );
                  } else {
                    widget.onOpenDetail();
                  }
                },
                child: Container(
                  padding: const EdgeInsets.fromLTRB(11, 8, 12, 8),
                  decoration: BoxDecoration(
                    color: LiquidTokens.elevated(context).withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 2.5,
                        height: 16,
                        margin: const EdgeInsets.only(top: 1, right: 8),
                        decoration: BoxDecoration(
                          color: accentColor.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                      Expanded(
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: '热评 · ${item.topComment!.authorName}：',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: LiquidTokens.accentStrong(context),
                                ),
                              ),
                              TextSpan(
                                text: i18n.td(item.topComment!.body),
                                style: TextStyle(
                                  fontSize: 12.2,
                                  height: 1.4,
                                  color: LiquidTokens.ink(context),
                                ),
                              ),
                            ],
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _TimelineActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final Color? activeColor;
  final VoidCallback? onTap;

  const _TimelineActionButton({
    super.key,
    required this.icon,
    required this.label,
    this.active = false,
    this.activeColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = active
        ? (activeColor ?? LiquidTokens.accentStrong(context))
        : LiquidTokens.muted(context);
    final inner = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16.5, color: color),
          if (label.isNotEmpty) ...[
            const SizedBox(width: 4.5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ],
      ),
    );
    return MouseRegion(
      cursor: onTap != null ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: onTap == null
          ? Opacity(opacity: 0.65, child: inner)
          : LiquidSpringControl(
              onTap: onTap,
              child: inner,
            ),
    );
  }
}

/// Sliver rendering a responsive Pipixia/X timeline feed (centered 680px column
/// on desktop, full width on mobile).
class PluginTimelineSliver extends StatelessWidget {
  final InstalledPluginRecord plugin;
  final List<PluginWorkItem> items;
  final PluginFeedDef? activeFeed;
  final PluginFeedPlayerController playerController;
  final bool showMediaBadge;
  final bool desktop;
  final ValueChanged<PluginWorkItem> onOpenDetail;
  final ValueChanged<PluginSearchTarget> onOpenSearchTarget;
  final ValueChanged<PluginWorkItem>? onRemoveLocalFavorite;

  const PluginTimelineSliver({
    super.key,
    required this.plugin,
    required this.items,
    required this.playerController,
    required this.onOpenDetail,
    required this.onOpenSearchTarget,
    this.activeFeed,
    this.showMediaBadge = false,
    this.desktop = false,
    this.onRemoveLocalFavorite,
  });

  @override
  Widget build(BuildContext context) {
    final seenCounts = <String, int>{};
    final itemKeys = List<ValueKey<String>>.generate(items.length, (i) {
      final rawId = items[i].id.trim();
      final base = rawId.isEmpty ? '__empty__' : rawId;
      final count = (seenCounts[base] ?? 0) + 1;
      seenCounts[base] = count;
      final suffix = count == 1 ? '' : '#$count';
      return ValueKey('timeline_card_${plugin.key}::$base$suffix');
    });

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(desktop ? 0 : 12, 4, desktop ? 0 : 12, 16),
      sliver: SliverList.separated(
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (ctx, idx) {
          final item = items[idx];
          final cardKey = itemKeys[idx];
          final card = PluginTimelineCard(
            key: cardKey,
            plugin: plugin,
            item: item,
            activeFeed: activeFeed,
            playerController: playerController,
            showMediaBadge: showMediaBadge,
            onOpenDetail: () => onOpenDetail(item),
            onOpenSearchTarget: onOpenSearchTarget,
            onRemoveLocalFavorite: onRemoveLocalFavorite != null
                ? () => onRemoveLocalFavorite!(item)
                : null,
          );
          if (!desktop) return card;
          return Center(
            key: cardKey,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: card,
            ),
          );
        },
      ),
    );
  }
}
