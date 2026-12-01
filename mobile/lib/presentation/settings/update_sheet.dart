import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';

import '../../core/network/app_updater.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/liquid_glass.dart';

Future<void> showAppUpdateSheet(
  BuildContext context, {
  required AppReleaseInfo release,
  Future<void> Function(String tagName)? onIgnoreVersion,
}) async {
  await showCupertinoModalPopup<void>(
    context: context,
    builder: (ctx) => _AppUpdateSheet(
      release: release,
      onIgnoreVersion: onIgnoreVersion,
    ),
  );
}

class _AppUpdateSheet extends StatefulWidget {
  final AppReleaseInfo release;
  final Future<void> Function(String tagName)? onIgnoreVersion;

  const _AppUpdateSheet({
    required this.release,
    this.onIgnoreVersion,
  });

  @override
  State<_AppUpdateSheet> createState() => _AppUpdateSheetState();
}

class _AppUpdateSheetState extends State<_AppUpdateSheet> {
  bool _downloading = false;
  bool _installing = false;
  int _received = 0;
  int _total = 0;
  File? _downloadedApk;
  CancelToken? _cancelToken;
  String? _error;
  String? _statusNote;

  @override
  void initState() {
    super.initState();
    _total = widget.release.apkSizeBytes;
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
      if (cached != null) {
        setState(() {
          _downloadedApk = cached;
          _statusNote = '已缓存新版安装包，可直接安装';
        });
        return;
      }
      final partialBytes =
          await AppUpdater.instance.getPartialApkSize(widget.release);
      if (mounted && partialBytes > 0) {
        setState(() {
          _received = partialBytes;
          if (widget.release.apkSizeBytes > 0) {
            _total = widget.release.apkSizeBytes;
          }
          _statusNote = '已保留 ${formatBytes(partialBytes)} 进度，可继续下载';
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

    final token = CancelToken();
    setState(() {
      _downloading = true;
      _cancelToken = token;
      _received = initialReceived;
      if (widget.release.apkSizeBytes > 0) {
        _total = widget.release.apkSizeBytes;
      }
      _error = null;
      _statusNote = initialReceived > 0
          ? '正在从断点继续下载...'
          : '正在从 GitHub Releases 下载安装包...';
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
            if (_statusNote != null && _statusNote!.startsWith('网络波动')) {
              _statusNote = '正在继续下载安装包...';
            }
          });
        },
        onRetry: (attempt, maxAttempts, delay) {
          if (!mounted) return;
          final seconds = delay.inSeconds < 1 ? 1 : delay.inSeconds;
          setState(() {
            _statusNote = '网络波动，$seconds 秒后自动第 $attempt/$maxAttempts 次续传...';
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _cancelToken = null;
        _downloadedApk = file;
        _statusNote = '下载完成，正在拉起系统安装器...';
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
        _cancelToken = null;
        _received = savedBytes;
        _error = '$e'.replaceFirst('Exception: ', '');
        _statusNote = savedBytes > 0
            ? '已保留 ${formatBytes(savedBytes)} 进度，点击下方按钮可继续下载'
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
      final res = await AppUpdater.instance.installApk(file.path);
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
    final target = widget.release.hasApkAsset
        ? widget.release.apkDownloadUrl
        : widget.release.htmlUrl;
    final ok = await AppUpdater.instance.openInBrowser(target);
    if (!ok && mounted) {
      await Clipboard.setData(ClipboardData(text: target));
      setState(() {
        _statusNote = '无法调起浏览器，已将下载链接复制到剪贴板';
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
    final release = widget.release;
    final progress = (_total > 0 && _received > 0)
        ? (_received / _total).clamp(0.0, 1.0)
        : 0.0;
    final pct = (progress * 100).round();
    final dateText = _formatDate(release.publishedAt);
    final sizeText = formatBytes(release.apkSizeBytes);
    final metaParts = [
      if (release.apkSizeBytes > 0) sizeText,
      if (dateText.isNotEmpty) '发布于 $dateText',
    ];
    final hasCached = _downloadedApk != null;

    return ClipRRect(
      borderRadius: const BorderRadius.vertical(
        top: Radius.circular(LiquidTokens.radiusSheet),
      ),
      child: LiquidGlassSurface(
        variant: LiquidGlassVariant.tinted,
        borderRadius: LiquidTokens.radiusSheet,
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 26),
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
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '发现新版本 ${release.tagName}',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '当前 v$kAppVersion → 最新 ${release.tagName}'
                          '${metaParts.isNotEmpty ? " · ${metaParts.join(' · ')}" : ""}',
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
                    child: const Text('关闭'),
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
                              : '本次发布暂无详细更新说明，建议更新至最新版本以获得更佳体验。',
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
                          ? (_total > 0 ? '正在下载安装包 $pct%' : '正在下载安装包...')
                          : (_total > 0 ? '已保留下载进度 $pct%' : '已保留部分下载进度'),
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
                    child: const Text(
                      '取消下载',
                      style: TextStyle(
                        color: CupertinoColors.systemRed,
                        fontWeight: FontWeight.w600,
                        fontSize: 14.5,
                      ),
                    ),
                  ),
                )
              else if (release.hasApkAsset)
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
                          ? '正在打开安装器...'
                          : (hasCached
                              ? '立即安装更新'
                              : (_received > 0
                                  ? (_total > 0 ? '继续下载 ($pct%)' : '继续下载')
                                  : '下载并安装')),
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
                    child: const Text(
                      '前往 GitHub 下载',
                      style: TextStyle(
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
                            '浏览器打开',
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
                              '忽略此版本',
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
      ),
    );
  }
}
