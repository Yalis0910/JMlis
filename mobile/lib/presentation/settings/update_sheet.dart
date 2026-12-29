import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/desktop/desktop_window_service.dart';
import '../../core/i18n/app_i18n.dart';
import '../../core/network/app_updater.dart';
import '../../core/platform/platform_capabilities.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/liquid_glass.dart';

Future<void> showAppUpdateSheet(
  BuildContext context, {
  required AppReleaseInfo release,
  Future<void> Function(String tagName)? onIgnoreVersion,
}) async {
  await showAdaptiveSheet<void>(
    context: context,
    maxWidth: 520,
    useRootNavigator: true,
    builder: (ctx) => _AppUpdateSheet(
      release: release,
      onIgnoreVersion: onIgnoreVersion,
    ),
  );
}

class _AppUpdateSheet extends ConsumerStatefulWidget {
  final AppReleaseInfo release;
  final Future<void> Function(String tagName)? onIgnoreVersion;

  const _AppUpdateSheet({
    required this.release,
    this.onIgnoreVersion,
  });

  @override
  ConsumerState<_AppUpdateSheet> createState() => _AppUpdateSheetState();
}

class _AppUpdateSheetState extends ConsumerState<_AppUpdateSheet> {
  bool _downloading = false;
  bool _installing = false;
  bool _retrying = false;
  int _received = 0;
  int _total = 0;
  File? _downloadedApk;
  CancelToken? _cancelToken;
  String? _error;
  String? _statusNote;

  @override
  void initState() {
    super.initState();
    _total = widget.release.activeAssetSizeBytes;
    _checkCachedApk();
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  Future<void> _checkCachedApk() async {
    try {
      final cached = await AppUpdater.instance.findCachedApk(widget.release);
      if (!mounted) return;
      final i18n = ref.read(appI18nProvider);
      if (cached != null) {
        setState(() {
          _downloadedApk = cached;
          _statusNote = i18n.s.updateCachedReady;
        });
        return;
      }
      final partialBytes =
          await AppUpdater.instance.getPartialApkSize(widget.release);
      if (mounted && partialBytes > 0) {
        setState(() {
          _received = partialBytes;
          if (widget.release.activeAssetSizeBytes > 0) {
            _total = widget.release.activeAssetSizeBytes;
          }
          _statusNote = i18n.fmt(i18n.s.updatePartialKeptTpl, {'bytes': formatBytes(partialBytes)});
        });
      }
    } catch (_) {}
  }

  Future<void> _startDownloadAndInstall() async {
    if (_downloading || _installing) return;
    if (_downloadedApk != null && await _downloadedApk!.exists()) {
      await _installFile(_downloadedApk!);
      return;
    }

    var initialReceived = 0;
    try {
      initialReceived =
          await AppUpdater.instance.getPartialApkSize(widget.release);
    } catch (_) {}
    if (!mounted) return;

    final i18n = ref.read(appI18nProvider);
    final token = CancelToken();
    setState(() {
      _downloading = true;
      _retrying = false;
      _cancelToken = token;
      _received = initialReceived;
      if (widget.release.activeAssetSizeBytes > 0) {
        _total = widget.release.activeAssetSizeBytes;
      }
      _error = null;
      _statusNote = initialReceived > 0
          ? i18n.s.updateResuming
          : i18n.s.updateDownloadingFromGh;
    });

    try {
      final file = await AppUpdater.instance.downloadApk(
        widget.release,
        cancelToken: token,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _received = received;
            if (total > 0) _total = total;
            if (_retrying) {
              _retrying = false;
              _statusNote = i18n.s.updateContinueDownload;
            }
          });
        },
        onRetry: (attempt, maxAttempts, delay) {
          if (!mounted) return;
          final seconds = delay.inSeconds < 1 ? 1 : delay.inSeconds;
          setState(() {
            _retrying = true;
            _statusNote = i18n.fmt(i18n.s.updateRetryWaitTpl, {
              'attempt': attempt,
              'max': maxAttempts,
              'sec': seconds,
            });
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _retrying = false;
        _cancelToken = null;
        _downloadedApk = file;
        _statusNote = i18n.s.updateDownloadedOpening;
      });
      await _installFile(file);
    } catch (e) {
      var savedBytes = 0;
      try {
        savedBytes =
            await AppUpdater.instance.getPartialApkSize(widget.release);
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _retrying = false;
        _cancelToken = null;
        _received = savedBytes;
        _error = '$e'.replaceFirst('Exception: ', '');
        _statusNote = savedBytes > 0
            ? i18n.fmt(i18n.s.updateFailedKeptTpl, {'bytes': formatBytes(savedBytes)})
            : null;
      });
    }
  }

  Future<void> _installFile(File file) async {
    if (_installing) return;
    setState(() {
      _installing = true;
      _error = null;
    });
    try {
      final res = await AppUpdater.instance.installOrRevealUpdate(
        file.path,
        onBeforeWindowsInstallerExit: () =>
            DesktopWindowService.instance.quitApp(),
      );
      if (!mounted) return;
      setState(() {
        _installing = false;
        if (res.opened) {
          _statusNote = res.message;
        } else {
          _error = res.message;
          _statusNote = null;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _installing = false;
        _error = '$e'.replaceFirst('Exception: ', '');
        _statusNote = null;
      });
    }
  }

  void _cancelDownload() {
    _cancelToken?.cancel();
  }

  Future<void> _openInBrowser() async {
    final target = widget.release.hasDownloadableAsset
        ? widget.release.activeDownloadUrl
        : widget.release.htmlUrl;
    final ok = await AppUpdater.instance.openInBrowser(target);
    if (!ok && mounted) {
      await Clipboard.setData(ClipboardData(text: target));
      setState(() {
        _statusNote = ref.read(appI18nProvider).s.updateCopiedLink;
      });
    }
  }

  String _formatDate(DateTime? dt) {
    if (dt == null) return '';
    final local = dt.toLocal();
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final release = widget.release;
    final progress = (_total > 0 && _received > 0)
        ? (_received / _total).clamp(0.0, 1.0)
        : 0.0;
    final pct = (progress * 100).round();
    final dateText = _formatDate(release.publishedAt);
    final sizeText = formatBytes(release.activeAssetSizeBytes);
    final metaParts = [
      if (release.activeAssetSizeBytes > 0) sizeText,
      if (dateText.isNotEmpty) i18n.fmt(i18n.s.updatePublishedAtTpl, {'date': dateText}),
    ];
    final hasCached = _downloadedApk != null;

    final isDialog = isAdaptiveDialogPresentation(context);
    final inner = SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, isDialog ? 18 : 14, 20, isDialog ? 20 : 26),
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
              const SizedBox(height: 14),
            ],
            Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          i18n.fmt(i18n.s.updateFoundTitleTpl, {'tag': release.tagName}),
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          i18n.fmt(i18n.s.updateVersionMetaTpl, {'cur': kAppVersion, 'tag': release.tagName}) +
                              (metaParts.isNotEmpty ? ' · ${metaParts.join(' · ')}' : ''),
                          style: TextStyle(
                            fontSize: 12,
                            color: LiquidTokens.muted(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                  CupertinoButton(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(32, 32),
                    onPressed: _downloading ? null : () => Navigator.of(context).pop(),
                    child: Text(i18n.s.close),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              LiquidSolidCard(
                padding: const EdgeInsets.all(14),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 200),
                  child: SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (release.title.isNotEmpty &&
                            release.title != release.tagName) ...[
                          Text(
                            release.title,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 6),
                        ],
                        Text(
                          release.body.isNotEmpty
                              ? release.body
                              : i18n.s.updateEmptyBody,
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.5,
                            color: LiquidTokens.ink(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (_downloading || (_received > 0 && !hasCached)) ...[
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _downloading
                          ? (_total > 0
                              ? i18n.fmt(i18n.s.updateProgressPctTpl, {'pct': pct})
                              : i18n.s.updateProgress)
                          : (_total > 0
                              ? i18n.fmt(i18n.s.updateKeptPctTpl, {'pct': pct})
                              : i18n.s.updateKeptProgress),
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: LiquidTokens.accentStrong(context),
                      ),
                    ),
                    Text(
                      _total > 0
                          ? '${formatBytes(_received)} / ${formatBytes(_total)}'
                          : formatBytes(_received),
                      style: TextStyle(
                        fontSize: 12,
                        color: LiquidTokens.muted(context),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    height: 7,
                    color: LiquidTokens.elevated(context),
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: _total > 0 ? progress : 0.25,
                      child: Container(
                        decoration: BoxDecoration(
                          color: LiquidTokens.scene(context),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
              if (_statusNote != null) ...[
                const SizedBox(height: 12),
                Text(
                  _statusNote!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: LiquidTokens.accentStrong(context),
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: CupertinoColors.systemRed,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              if (_downloading)
                LiquidSpringControl(
                  onTap: _cancelDownload,
                  child: Container(
                    height: 46,
                    decoration: BoxDecoration(
                      color: LiquidTokens.elevated(context),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      i18n.s.updateCancelDownload,
                      style: const TextStyle(
                        color: CupertinoColors.systemRed,
                        fontWeight: FontWeight.w600,
                        fontSize: 14.5,
                      ),
                    ),
                  ),
                )
              else if (release.hasDownloadableAsset)
                LiquidSpringControl(
                  onTap: _installing ? null : _startDownloadAndInstall,
                  child: Container(
                    height: 46,
                    decoration: BoxDecoration(
                      color: LiquidTokens.scene(context),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      _installing
                          ? i18n.s.updateOpeningInstaller
                          : (hasCached
                              ? (isDesktopPlatform && !release.activeAssetName.toLowerCase().endsWith('.exe')
                                  ? i18n.s.desktopOpenFolder
                                  : i18n.s.updateInstallNow)
                              : (_received > 0
                                  ? (_total > 0
                                      ? i18n.fmt(i18n.s.updateResumePctTpl, {'pct': pct})
                                      : i18n.s.updateResume)
                                  : (isDesktopPlatform && !release.activeAssetName.toLowerCase().endsWith('.exe')
                                      ? i18n.s.desktopDownloadUpdate
                                      : i18n.s.updateDownloadAndInstall))),
                      style: const TextStyle(
                        color: CupertinoColors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 14.5,
                      ),
                    ),
                  ),
                )
              else
                LiquidSpringControl(
                  onTap: _openInBrowser,
                  child: Container(
                    height: 46,
                    decoration: BoxDecoration(
                      color: LiquidTokens.scene(context),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      i18n.s.updateGoGithub,
                      style: const TextStyle(
                        color: CupertinoColors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 14.5,
                      ),
                    ),
                  ),
                ),
              if (!_downloading) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: LiquidSpringControl(
                        onTap: _openInBrowser,
                        child: Container(
                          height: 40,
                          decoration: BoxDecoration(
                            color: LiquidTokens.elevated(context),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            i18n.s.updateOpenInBrowser,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: LiquidTokens.accentStrong(context),
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (widget.onIgnoreVersion != null) ...[
                      const SizedBox(width: 10),
                      Expanded(
                        child: LiquidSpringControl(
                          onTap: () async {
                            final navigator = Navigator.of(context);
                            await widget.onIgnoreVersion!(release.tagName);
                            if (!mounted) return;
                            navigator.pop();
                          },
                          child: Container(
                            height: 40,
                            decoration: BoxDecoration(
                              color: LiquidTokens.elevated(context),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              i18n.s.updateIgnoreVersion,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: LiquidTokens.muted(context),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ],
          ),
        ),
      );
    if (isDialog) {
      return PopScope(
        canPop: !_downloading,
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          child: inner,
        ),
      );
    }
    return PopScope(
      canPop: !_downloading,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.86,
        ),
        child: ClipRRect(
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(LiquidTokens.radiusSheet),
          ),
          child: LiquidGlassSurface(
            variant: LiquidGlassVariant.tinted,
            borderRadius: LiquidTokens.radiusSheet,
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              child: inner,
            ),
          ),
        ),
      ),
    );
  }
}
