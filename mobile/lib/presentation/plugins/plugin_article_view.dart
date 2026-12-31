import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../plugins/models/plugin_models.dart';
import '../theme/liquid_glass_theme.dart';
import 'plugin_feed_player_controller.dart';
import 'plugin_lightbox_viewer.dart';
import 'plugin_timeline_view.dart';
import 'plugin_ui_primitives.dart';
import 'plugin_widgets.dart';

/// Native rich mixed-media article renderer for `PluginDetailLayout.article`
/// styled with editorial magazine rhythm:
/// - Subtle reading meta line (`约 N 字 · M 张图 · K 个视频`)
/// - Left-accented section headings with generous top breathing room
/// - Comfortable reading line-height (`1.78`) & paragraph spacing
/// - Soft framed images with `1/N` badge when multi-image, opening lightbox
/// - Seamless inline video playback via shared [PluginFeedPlayerController]
class PluginArticleBlocksView extends ConsumerWidget {
  final InstalledPluginRecord plugin;
  final String workId;
  final String title;
  final List<PluginContentBlock> blocks;
  final PluginFeedPlayerController playerController;
  final bool desktop;

  const PluginArticleBlocksView({
    super.key,
    required this.plugin,
    required this.workId,
    required this.title,
    required this.blocks,
    required this.playerController,
    this.desktop = false,
  });

  List<PluginLightboxItem> _buildLightboxItems() {
    final items = <PluginLightboxItem>[];
    for (final b in blocks) {
      if (!b.isImage) continue;
      items.add(
        PluginLightboxItem(
          url: b.fullUrl,
          preview: b.displayPreview,
          title: title,
          alt: b.caption,
        ),
      );
    }
    return items;
  }

  void _openImageAt(BuildContext context, List<PluginLightboxItem> allImages, int imageIdx) {
    if (allImages.isEmpty) return;
    Navigator.of(context, rootNavigator: true).push(
      CupertinoPageRoute(
        fullscreenDialog: true,
        builder: (_) => PluginLightboxViewer(
          pluginKey: plugin.key,
          items: allImages,
          initialIndex: imageIdx.clamp(0, allImages.length - 1),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final i18n = ref.watch(appI18nProvider);
    final accent = parsePluginColor(plugin.manifest.color, LiquidTokens.accentStrong(context));
    final isDark = LiquidTokens.isDark(context);
    final allImages = _buildLightboxItems();
    var imageCounter = 0;

    final totalChars = blocks
        .where((b) => b.isText)
        .fold<int>(0, (sum, b) => sum + b.text.trim().length);
    final videoCount = blocks.where((b) => !b.isText && !b.isImage).length;
    final stats = <PluginMetaStatItem>[
      if (totalChars >= 20)
        PluginMetaStatItem(
          icon: CupertinoIcons.doc_text,
          text: '约 $totalChars 字',
        ),
      if (allImages.isNotEmpty)
        PluginMetaStatItem(
          icon: CupertinoIcons.photo,
          text: '${allImages.length} 张图',
        ),
      if (videoCount > 0)
        PluginMetaStatItem(
          icon: CupertinoIcons.play_rectangle,
          text: '$videoCount 个视频',
        ),
    ];

    return SelectableRegion(
      selectionControls: cupertinoTextSelectionHandleControls,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (stats.isNotEmpty) ...[
            PluginMetaStatRow(items: stats, fontSize: 12, iconSize: 12.5, spacing: 14),
            const SizedBox(height: 12),
            Container(height: 0.6, color: LiquidTokens.separator(context)),
            const SizedBox(height: 18),
          ],
          for (var i = 0; i < blocks.length; i++) ...[
            if (i > 0)
              SizedBox(
                height: blocks[i].isText && blocks[i].heading
                    ? 24
                    : (blocks[i].isText && blocks[i - 1].isText ? 14 : 18),
              ),
            Builder(
              builder: (ctx) {
                final b = blocks[i];
                if (b.isText) {
                  if (b.heading) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Container(
                          width: 3,
                          height: 18,
                          margin: const EdgeInsets.only(right: 10),
                          decoration: BoxDecoration(
                            color: accent,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            i18n.td(b.text),
                            style: TextStyle(
                              fontSize: desktop ? 18.5 : 17.5,
                              fontWeight: FontWeight.w700,
                              height: 1.4,
                              color: LiquidTokens.ink(ctx),
                            ),
                          ),
                        ),
                      ],
                    );
                  }
                  return Text(
                    i18n.td(b.text),
                    style: TextStyle(
                      fontSize: desktop ? 15.5 : 15.0,
                      fontWeight: FontWeight.w400,
                      height: 1.78,
                      color: LiquidTokens.ink(ctx),
                    ),
                  );
                }

                if (b.isImage) {
                  final imgIdx = imageCounter++;
                  final fallbackUrls = (b.fullUrl.isNotEmpty && b.fullUrl != b.displayPreview)
                      ? <String>[b.fullUrl]
                      : const <String>[];
                  final aspect = b.aspect?.clamp(0.45, 2.2);
                  final Widget imgContent = PluginCoverImage(
                    pluginKey: plugin.key,
                    url: b.displayPreview,
                    fallbackUrls: fallbackUrls,
                    borderRadius: 0,
                    fit: BoxFit.contain,
                    allowPreview: true,
                    tapToPreview: false,
                  );

                  final Widget frame = DecoratedBox(
                    decoration: BoxDecoration(
                      color: LiquidTokens.elevated(ctx).withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: LiquidTokens.separator(ctx),
                        width: 0.7,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF0E1B1F)
                              .withValues(alpha: isDark ? 0.28 : 0.06),
                          blurRadius: 16,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(13.5),
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: desktop ? 560 : 460,
                            ),
                            child: aspect != null
                                ? AspectRatio(
                                    aspectRatio: aspect,
                                    child: imgContent,
                                  )
                                : imgContent,
                          ),
                          if (allImages.length > 1)
                            Positioned(
                              right: 10,
                              bottom: 10,
                              child: IgnorePointer(
                                child: PluginBadgePill(
                                  label: '${imgIdx + 1}/${allImages.length}',
                                  compact: true,
                                  darkOverlay: true,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  );

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          key: ValueKey('article_image_block_$imgIdx'),
                          onTap: () => _openImageAt(ctx, allImages, imgIdx),
                          child: frame,
                        ),
                      ),
                      if (b.caption.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          i18n.td(b.caption),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12.2,
                            fontStyle: FontStyle.italic,
                            height: 1.4,
                            color: LiquidTokens.muted(ctx),
                          ),
                        ),
                      ],
                    ],
                  );
                }

                // video block
                final att = PluginMediaAttachment(
                  type: 'video',
                  preview: b.displayPreview,
                  aspect: b.aspect ?? (16 / 9),
                  duration: b.duration,
                  chapterId: b.chapterId.isNotEmpty ? b.chapterId : workId,
                  alt: b.title,
                );
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    PluginInlineMediaCarousel(
                      key: ValueKey('article_video_block_${att.chapterId}_$i'),
                      plugin: plugin,
                      workId: workId,
                      title: b.title.isNotEmpty ? b.title : title,
                      attachments: [att],
                      playerController: playerController,
                      maxAspect: 1.9,
                      minAspect: 0.56,
                      borderRadius: 14,
                    ),
                    if (b.title.isNotEmpty) ...[
                      const SizedBox(height: 7),
                      Text(
                        i18n.td(b.title),
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: LiquidTokens.muted(ctx),
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}
