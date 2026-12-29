import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../../plugins/models/plugin_models.dart';
import '../../plugins/providers/plugin_controller.dart';
import '../../plugins/runtime/browser_transport.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/desktop_ui.dart';
import '../widgets/liquid_glass.dart';

String pluginMediaTypeLabel(PluginMediaType type) => switch (type) {
      PluginMediaType.comic => '漫画',
      PluginMediaType.novel => '小说',
      PluginMediaType.video => '视频',
    };

IconData pluginMediaTypeIcon(PluginMediaType type) => switch (type) {
      PluginMediaType.comic => CupertinoIcons.book_circle,
      PluginMediaType.novel => CupertinoIcons.doc_text,
      PluginMediaType.video => CupertinoIcons.play_circle,
    };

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

/// Cover widget inheriting `CoverPrivacyMode` (`show` / `blur` / `hide` +
/// custom hidden cover image) and loading plugin covers through `PluginHostBridge`.
class PluginCoverImage extends ConsumerStatefulWidget {
  final String pluginKey;
  final String url;
  final double? width;
  final double? height;
  final double borderRadius;
  final BoxFit fit;
  final IconData fallbackIcon;

  const PluginCoverImage({
    super.key,
    required this.pluginKey,
    required this.url,
    this.width,
    this.height,
    this.borderRadius = 12,
    this.fit = BoxFit.cover,
    this.fallbackIcon = CupertinoIcons.photo,
  });

  @override
  ConsumerState<PluginCoverImage> createState() => _PluginCoverImageState();
}

class _PluginCoverImageState extends ConsumerState<PluginCoverImage> {
  File? _file;
  bool _loading = false;
  String _loadedKey = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant PluginCoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pluginKey != widget.pluginKey || oldWidget.url != widget.url) {
      _load();
    }
  }

  Future<void> _load() async {
    final key = '${widget.pluginKey}|${widget.url}';
    if (_loadedKey == key) return;
    _loadedKey = key;
    if (widget.url.trim().isEmpty) {
      if (mounted) {
        setState(() {
          _file = null;
          _loading = false;
        });
      }
      return;
    }
    setState(() {
      _file = null;
      _loading = true;
    });
    final file = await ref.read(pluginControllerProvider.notifier).fetchCoverFile(
          pluginKey: widget.pluginKey,
          coverUrl: widget.url,
        );
    if (!mounted || _loadedKey != key) return;
    setState(() {
      _file = file;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final privacy = ref.watch(hybridControllerProvider.select((s) => s.settings.coverPrivacyMode));
    final customHidden =
        ref.watch(hybridControllerProvider.select((s) => s.settings.customHiddenCoverPath));

    if (privacy == CoverPrivacyMode.hide) {
      return HiddenCoverView(
        customCoverPath: customHidden,
        width: widget.width,
        height: widget.height,
        borderRadius: widget.borderRadius,
        fit: widget.fit,
      );
    }

    Widget content;
    if (_file != null) {
      content = Image.file(
        _file!,
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => _fallback(context),
      );
    } else if (_loading) {
      content = Container(
        width: widget.width,
        height: widget.height,
        color: LiquidTokens.elevated(context),
        alignment: Alignment.center,
        child: const CupertinoActivityIndicator(radius: 9),
      );
    } else {
      content = _fallback(context);
    }

    if (privacy == CoverPrivacyMode.blur) {
      content = ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: content,
      );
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

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              code == PluginErrorCode.loginRequired
                  ? CupertinoIcons.person_crop_circle_badge_exclam
                  : CupertinoIcons.exclamationmark_triangle,
              size: 38,
              color: LiquidTokens.muted(context),
            ),
            const SizedBox(height: 12),
            Text(
              title,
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
              style: TextStyle(fontSize: 13, color: LiquidTokens.muted(context)),
            ),
            if (code == PluginErrorCode.cloudflare || code == PluginErrorCode.confirmRequired) ...[
              const SizedBox(height: 6),
              Text(
                onSolveChallenge != null
                    ? '提示：点击「去验证并重试」将在隔离浏览器中完成人机/年龄确认，完成后自动同步 Cookie 并重试一次。'
                    : '提示：可在「插件管理 → 站点账号」中打开内置浏览器或手动导入 Cookie。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: LiquidTokens.accentStrong(context)),
              ),
            ],
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                if (onSolveChallenge != null &&
                    (code == PluginErrorCode.cloudflare ||
                        code == PluginErrorCode.confirmRequired))
                  CupertinoButton.filled(
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                    onPressed: onSolveChallenge,
                    child: const Text('去验证并重试', style: TextStyle(fontSize: 13.5)),
                  ),
                if (onRetry != null)
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                    color: (onSolveChallenge != null &&
                            (code == PluginErrorCode.cloudflare ||
                                code == PluginErrorCode.confirmRequired))
                        ? LiquidTokens.elevated(context)
                        : LiquidTokens.scene(context),
                    onPressed: onRetry,
                    child: Text(
                      '重试',
                      style: TextStyle(
                        fontSize: 13.5,
                        color: (onSolveChallenge != null &&
                                (code == PluginErrorCode.cloudflare ||
                                    code == PluginErrorCode.confirmRequired))
                            ? LiquidTokens.ink(context)
                            : CupertinoColors.white,
                      ),
                    ),
                  ),
                if (onOpenAccount != null &&
                    (code == PluginErrorCode.loginRequired ||
                        code == PluginErrorCode.cloudflare))
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    onPressed: onOpenAccount,
                    child: const Text('账号 / 导入 Cookie', style: TextStyle(fontSize: 13.5)),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

Widget _wrapKeyboardSafeCompactSheet({
  required BuildContext context,
  required bool isDialog,
  required Widget child,
}) {
  if (isDialog) return child;
  final media = MediaQuery.of(context);
  final maxViewport = math.max(0.0, media.size.height - media.viewInsets.bottom);
  final upper = math.min(maxViewport, media.size.height * 0.84);
  final maxSheetHeight = (maxViewport * 0.86).clamp(math.min(220.0, upper), upper).toDouble();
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
          child: child,
        ),
      ),
    ),
  );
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
    final isDialog = isAdaptiveDialogPresentation(context);

    final inner = SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, isDialog ? 18 : 12, 20, isDialog ? 20 : 28),
        child: SingleChildScrollView(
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
                    child: Text(
                      '${widget.plugin.manifest.name} · 站点账号',
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                    ),
                  ),
                  CupertinoButton(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(32, 32),
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('完成'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              LiquidSolidCard(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _account?.loggedIn == true
                          ? '状态：已登录（${_account!.username}）'
                          : '状态：未登录 / 游客模式',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: _account?.loggedIn == true
                            ? LiquidTokens.accentStrong(context)
                            : LiquidTokens.muted(context),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '隔离域名：${widget.plugin.manifest.domains.join(', ')}\n'
                      '已存 Cookie 键 (${_cookieNames.length})：${_cookieNames.isEmpty ? '无' : _cookieNames.join(', ')}',
                      style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(context)),
                    ),
                  ],
                ),
              ),
              if (supportsPassword) ...[
                const SizedBox(height: 14),
                const Text('账号密码登录', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                CupertinoTextField(controller: _userCtrl, placeholder: '用户名 / 邮箱'),
                const SizedBox(height: 8),
                CupertinoTextField(controller: _passCtrl, placeholder: '密码', obscureText: true),
                const SizedBox(height: 10),
                CupertinoButton.filled(
                  onPressed: _busy ? null : _doPasswordLogin,
                  child: const Text('登录并加密保存'),
                ),
              ],
              if (widget.plugin.manifest.homepage.isNotEmpty ||
                  widget.plugin.manifest.domains.isNotEmpty) ...[
                const SizedBox(height: 14),
                CupertinoButton(
                  color: LiquidTokens.accentSoft(context),
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  onPressed: _busy ? null : _openWebViewLogin,
                  child: Text(
                    '内置网页登录 / 过盾（自动同步 Cookie & UA）',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: LiquidTokens.accentStrong(context),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              const Text('手动导入 Cookie（安全加密托管）',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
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
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: CupertinoButton.filled(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      onPressed: _busy ? null : _doImportCookies,
                      child: const Text('导入 Cookie', style: TextStyle(fontSize: 14)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    color: CupertinoColors.destructiveRed.withValues(alpha: 0.14),
                    onPressed: _busy ? null : _doLogout,
                    child: const Text(
                      '退出清零',
                      style: TextStyle(color: CupertinoColors.destructiveRed, fontSize: 14),
                    ),
                  ),
                ],
              ),
              if (_statusMsg != null) ...[
                const SizedBox(height: 10),
                Text(
                  _statusMsg!,
                  style: TextStyle(fontSize: 12.5, color: LiquidTokens.accentStrong(context)),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    return _wrapKeyboardSafeCompactSheet(
      context: context,
      isDialog: isDialog,
      child: inner,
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
    final isDialog = isAdaptiveDialogPresentation(context);
    final inner = SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, isDialog ? 18 : 12, 20, isDialog ? 20 : 28),
        child: SingleChildScrollView(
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
                    child: Text(
                      '${widget.plugin.manifest.name} · 设置',
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                    ),
                  ),
                  CupertinoButton(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(32, 32),
                    onPressed: _save,
                    child: const Text('保存'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (settings.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Text(
                    '此插件未声明额外设置项',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: LiquidTokens.muted(context)),
                  ),
                )
              else
                for (final def in settings) ...[
                  if (def.type == 'switch')
                    CupertinoListTile(
                      title: Text(def.label),
                      subtitle: def.description.isNotEmpty ? Text(def.description) : null,
                      trailing: CupertinoSwitch(
                        value: _values[def.key] == true,
                        onChanged: (v) => setState(() => _values[def.key] = v),
                      ),
                    )
                  else if (def.type == 'select') ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(def.label, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              for (final opt in def.options)
                                CupertinoButton(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                  minimumSize: Size.zero,
                                  color: (_values[def.key]?.toString() == opt.value)
                                      ? LiquidTokens.scene(context)
                                      : LiquidTokens.elevated(context),
                                  onPressed: () => setState(() => _values[def.key] = opt.value),
                                  child: Text(
                                    opt.label,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: (_values[def.key]?.toString() == opt.value)
                                          ? CupertinoColors.white
                                          : LiquidTokens.ink(context),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ] else ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(def.label, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                          const SizedBox(height: 6),
                          CupertinoTextField(
                            controller: _textCtrls[def.key],
                            obscureText: def.secret,
                            placeholder: def.description,
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
            ],
          ),
        ),
      ),
    );
    return _wrapKeyboardSafeCompactSheet(
      context: context,
      isDialog: isDialog,
      child: inner,
    );
  }
}
