import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../widgets/comic_widgets.dart';

/// 统一规范化轻小说本地书架封面 URL（保留同源媒体代理路径）。
String sanitizeNovelShelfCoverUrl(String raw) {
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

Future<String?> pickNovelCloudFolder(
  BuildContext context,
  WidgetRef ref,
  List<FavoriteFolder> folders, {
  String? title,
}) {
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

class NovelCloudFavResult {
  final bool cancelled;
  final bool isFavorite;
  final String message;

  const NovelCloudFavResult({
    this.cancelled = false,
    required this.isFavorite,
    this.message = '',
  });
}

/// 轻小说云端收藏统一交互（登录引导 + 选文件夹收藏 / 移动文件夹 / 取消收藏）。
Future<NovelCloudFavResult> toggleNovelCloudFavorite(
  BuildContext context,
  WidgetRef ref, {
  required String novelId,
  required bool? currentIsFavorite,
}) async {
  final i18n = ref.read(appI18nProvider);
  final hybrid = ref.read(hybridControllerProvider);
  if (!hybrid.account.isLoggedIn) {
    final ok = await showAccountLoginSheet(context, ref);
    if (!ok) {
      return NovelCloudFavResult(cancelled: true, isFavorite: currentIsFavorite == true);
    }
  }

  final src = ref.read(hybridControllerProvider.notifier).activeSource;
  var isFav = currentIsFavorite;
  if (isFav == null) {
    try {
      final detail = await src.getNovelDetail(novelId);
      isFav = detail.isFavorite == true;
    } catch (_) {
      isFav = false;
    }
  }

  final favPage = await src.getNovelFavorites(page: 1).catchError((_) => const NovelFavoritesPageResult());
  if (!context.mounted) {
    return NovelCloudFavResult(cancelled: true, isFavorite: isFav);
  }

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
      if (action == null) {
        return const NovelCloudFavResult(cancelled: true, isFavorite: true);
      }
      if (action == 'move') {
        if (!context.mounted) {
          return const NovelCloudFavResult(cancelled: true, isFavorite: true);
        }
        final chosen = await pickNovelCloudFolder(
          context,
          ref,
          favPage.folders,
          title: i18n.s.chooseTargetCloudFolder,
        );
        if (chosen == null) {
          return const NovelCloudFavResult(cancelled: true, isFavorite: true);
        }
        await src.toggleNovelFavorite(novelId, folderId: chosen);
        return NovelCloudFavResult(isFavorite: true, message: i18n.s.cloudFavMovedHint);
      }
    }
    await src.toggleNovelFavorite(novelId);
    return NovelCloudFavResult(isFavorite: false, message: i18n.s.cloudFavRemovedHint);
  } else {
    String? folderId;
    if (favPage.folders.isNotEmpty && context.mounted) {
      final chosen = await pickNovelCloudFolder(context, ref, favPage.folders);
      if (chosen == null) {
        return const NovelCloudFavResult(cancelled: true, isFavorite: false);
      }
      folderId = chosen;
    }
    await src.toggleNovelFavorite(novelId, folderId: folderId);
    return NovelCloudFavResult(isFavorite: true, message: i18n.s.cloudFavAddedHint);
  }
}
