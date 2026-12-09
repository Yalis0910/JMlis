import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/network/app_proxy.dart';
import '../../core/network/app_updater.dart';
import '../../core/network/pairing_uri.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/comic_widgets.dart';
import '../widgets/liquid_glass.dart';
import 'qr_scanner_screen.dart';
import 'update_sheet.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late TextEditingController _urlCtrl;
  late TextEditingController _tokenCtrl;
  late TextEditingController _proxyUrlCtrl;
  late TextEditingController _proxyUserCtrl;
  late TextEditingController _proxyPassCtrl;
  late TextEditingController _blockTagCtrl;
  bool _obscureProxyPass = true;
  bool _testingProxy = false;
  bool _checkingIn = false;

  @override
  void initState() {
    super.initState();
    final s = ref.read(hybridControllerProvider).settings;
    _urlCtrl = TextEditingController(text: s.serverUrl);
    _tokenCtrl = TextEditingController(text: s.panelToken);
    _proxyUrlCtrl = TextEditingController(text: s.proxyUrl);
    _proxyUserCtrl = TextEditingController(text: s.proxyUsername);
    _proxyPassCtrl = TextEditingController(text: s.proxyPassword);
    _blockTagCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _tokenCtrl.dispose();
    _proxyUrlCtrl.dispose();
    _proxyUserCtrl.dispose();
    _proxyPassCtrl.dispose();
    _blockTagCtrl.dispose();
    super.dispose();
  }

  Future<void> _doCheckin() async {
    if (_checkingIn) return;
    setState(() => _checkingIn = true);
    try {
      final res = await ref.read(hybridControllerProvider.notifier).dailyCheckin();
      if (mounted) {
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: Text(res.alreadyCheckedIn ? '今日已签到' : '签到成功'),
            content: Text(res.message),
            actions: [CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx))],
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: const Text('签到失败'),
            content: Text('$e'.replaceFirst('Exception: ', '')),
            actions: [CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx))],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _checkingIn = false);
    }
  }

  Future<void> _showProbeOutcomeDialog({
    required LanProbeResult probe,
    required String targetUrl,
    ConnectionPreference? nextPreference,
    bool isPairing = false,
  }) async {
    if (!mounted) return;
    if (probe.pinAuthFailed) {
      await showCupertinoDialog<void>(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: const Text('需要 PIN 锁验证'),
          content: Text(probe.message),
          actions: [
            CupertinoDialogAction(
              child: const Text('取消'),
              onPressed: () => Navigator.pop(ctx),
            ),
            CupertinoDialogAction(
              isDefaultAction: true,
              child: const Text('输入 PIN 解锁'),
              onPressed: () {
                Navigator.pop(ctx);
                _promptPinUnlock(targetUrl, nextPreference: nextPreference);
              },
            ),
          ],
        ),
      );
      return;
    }
    final title = probe.lanReachable
        ? (isPairing ? '配对成功' : '连接成功')
        : (isPairing ? '已导入配置' : '探测结果');
    final detail = probe.lanReachable && probe.matchedUrl.isNotEmpty
        ? '${probe.message}\n当前生效地址：${probe.matchedUrl}'
        : probe.message;
    await showCupertinoDialog<void>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(title),
        content: Text(detail),
        actions: [
          CupertinoDialogAction(
            child: const Text('好'),
            onPressed: () => Navigator.pop(ctx),
          ),
        ],
      ),
    );
  }

  Future<void> _promptPinUnlock(
    String serverUrl, {
    ConnectionPreference? nextPreference,
  }) async {
    final pinCtrl = TextEditingController();
    final pin = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('输入局域网 PIN 码'),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '服务端（$serverUrl）已开启 PIN 锁，请输入 PIN 解锁并获取访问 Token。',
                style: const TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 10),
              CupertinoTextField(
                controller: pinCtrl,
                placeholder: '请输入 PIN 码',
                obscureText: true,
                keyboardType: TextInputType.number,
                autofocus: true,
              ),
            ],
          ),
        ),
        actions: [
          CupertinoDialogAction(
            child: const Text('取消'),
            onPressed: () => Navigator.pop(ctx),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            child: const Text('解锁并连接'),
            onPressed: () => Navigator.pop(ctx, pinCtrl.text.trim()),
          ),
        ],
      ),
    );
    Future<void>.delayed(const Duration(milliseconds: 400), pinCtrl.dispose);
    if (pin == null || pin.isEmpty || !mounted) return;

    final ctrl = ref.read(hybridControllerProvider.notifier);
    try {
      final token = await ctrl.unlockLanPin(serverUrl, pin);
      if (!mounted) return;
      final current = ref.read(hybridControllerProvider).settings;
      _urlCtrl.text = serverUrl;
      _tokenCtrl.text = token;
      final resolvedPref = nextPreference ??
          (current.preference == ConnectionPreference.directOnly
              ? ConnectionPreference.auto
              : current.preference);
      await ctrl.updateSettings(
        current.copyWith(
          serverUrl: serverUrl,
          panelToken: token,
          preference: resolvedPref,
        ),
      );
      final probe = await ctrl.probeAndSwitch();
      await _showProbeOutcomeDialog(probe: probe, targetUrl: serverUrl);
    } catch (e) {
      if (!mounted) return;
      await showCupertinoDialog<void>(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: const Text('解锁失败'),
          content: Text('$e'.replaceFirst('Exception: ', '')),
          actions: [
            CupertinoDialogAction(
              child: const Text('好'),
              onPressed: () => Navigator.pop(ctx),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _applyPairingConfig(PairingConfig config) async {
    final ctrl = ref.read(hybridControllerProvider.notifier);
    final current = ref.read(hybridControllerProvider).settings;
    final prevUrl = _urlCtrl.text.trim().isNotEmpty ? _urlCtrl.text.trim() : current.serverUrl.trim();
    final nextPreference = current.preference == ConnectionPreference.directOnly
        ? ConnectionPreference.auto
        : current.preference;

    final probe = await ctrl.probeCandidates(config.candidateUrls, config.panelToken);
    if (!mounted) return;

    if (probe.lanReachable) {
      final targetUrl = probe.matchedUrl.isNotEmpty ? probe.matchedUrl : config.serverUrl;
      _urlCtrl.text = targetUrl;
      _tokenCtrl.text = config.panelToken;
      final settingsChanged = current.serverUrl != targetUrl ||
          current.panelToken != config.panelToken ||
          current.preference != nextPreference;
      await ctrl.updateSettings(
        current.copyWith(
          serverUrl: targetUrl,
          panelToken: config.panelToken,
          preference: nextPreference,
        ),
      );
      final finalProbe = settingsChanged ? probe : await ctrl.probeAndSwitch();
      await _showProbeOutcomeDialog(
        probe: finalProbe,
        targetUrl: targetUrl,
        nextPreference: nextPreference,
        isPairing: true,
      );
      return;
    }

    if (probe.pinAuthFailed) {
      final targetUrl = probe.matchedUrl.isNotEmpty ? probe.matchedUrl : config.serverUrl;
      await _showProbeOutcomeDialog(
        probe: probe,
        targetUrl: targetUrl,
        nextPreference: nextPreference,
        isPairing: true,
      );
      return;
    }

    // 全部候选地址均不可达时，若用户原本已配置其他地址，默认保留原地址以免覆盖可用配置
    final normalizedPrevUrl = prevUrl.replaceAll(RegExp(r'/+$'), '');
    if (normalizedPrevUrl.isNotEmpty && !config.candidateUrls.contains(normalizedPrevUrl)) {
      await showCupertinoDialog<void>(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: const Text('配对连接失败'),
          content: Text(
            '无法连接到配对地址（${config.candidateUrls.join('、')}），已保留当前地址：\n$prevUrl\n\n请确认手机与电脑处于同一局域网，或电脑防火墙已放行对应端口。',
          ),
          actions: [
            CupertinoDialogAction(
              child: const Text('仍替换为导入地址'),
              onPressed: () async {
                Navigator.pop(ctx);
                _urlCtrl.text = config.serverUrl;
                _tokenCtrl.text = config.panelToken;
                await ctrl.updateSettings(
                  current.copyWith(
                    serverUrl: config.serverUrl,
                    panelToken: config.panelToken,
                    preference: nextPreference,
                  ),
                );
              },
            ),
            CupertinoDialogAction(
              isDefaultAction: true,
              child: const Text('保留原地址'),
              onPressed: () => Navigator.pop(ctx),
            ),
          ],
        ),
      );
      return;
    }

    _urlCtrl.text = config.serverUrl;
    _tokenCtrl.text = config.panelToken;
    await ctrl.updateSettings(
      current.copyWith(
        serverUrl: config.serverUrl,
        panelToken: config.panelToken,
        preference: nextPreference,
      ),
    );
    await _showProbeOutcomeDialog(
      probe: probe,
      targetUrl: config.serverUrl,
      nextPreference: nextPreference,
      isPairing: true,
    );
  }

  Future<void> _scanPairingQr() async {
    final config = await Navigator.of(context, rootNavigator: true).push<PairingConfig>(
      CupertinoPageRoute(
        builder: (_) => const QrScannerScreen(),
      ),
    );
    if (config == null || !mounted) return;
    await _applyPairingConfig(config);
  }

  Future<void> _importPairingUri() async {
    final pairCtrl = TextEditingController();
    final raw = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('导入局域网配对串'),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: CupertinoTextField(
            controller: pairCtrl,
            placeholder: '粘贴 jmlis://connect?... 或 http://IP:8800',
            autofocus: true,
          ),
        ),
        actions: [
          CupertinoDialogAction(
            child: const Text('取消'),
            onPressed: () => Navigator.pop(ctx),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            child: const Text('导入并连接'),
            onPressed: () => Navigator.pop(ctx, pairCtrl.text.trim()),
          ),
        ],
      ),
    );
    Future<void>.delayed(const Duration(milliseconds: 400), pairCtrl.dispose);
    if (raw == null || raw.isEmpty || !mounted) return;

    final config = parsePairingPayload(raw);
    if (config == null) {
      showCupertinoDialog(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: const Text('格式无效'),
          content: const Text('请粘贴 Web 设置页复制的 jmlis://connect?... 配对串或完整 http 地址。'),
          actions: [
            CupertinoDialogAction(child: const Text('好'), onPressed: () => Navigator.pop(ctx)),
          ],
        ),
      );
      return;
    }

    await _applyPairingConfig(config);
  }

  Future<void> _openDailyCalendar() async {
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => _DailyCalendarSheet(
        onCheckin: () async {
          final res = await ref.read(hybridControllerProvider.notifier).dailyCheckin();
          return res;
        },
        loadDaily: () => ref.read(hybridControllerProvider.notifier).getDailyInfo(),
      ),
    );
  }

  Future<void> _checkUpdates() async {
    final ctrl = ref.read(hybridControllerProvider.notifier);
    try {
      final info = await ctrl.checkForUpdates(silent: false);
      if (!mounted || info == null) return;
      if (info.hasUpdate) {
        await showAppUpdateSheet(
          context,
          release: info,
          onIgnoreVersion: (tag) => ctrl.ignoreUpdateVersion(tag),
        );
      } else {
        await showCupertinoDialog<void>(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: const Text('已是最新版本'),
            content: Text('当前版本 v$kAppVersion 已是最新（远端最新：${info.tagName}）。'),
            actions: [
              CupertinoDialogAction(
                child: const Text('好'),
                onPressed: () => Navigator.pop(ctx),
              ),
            ],
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      await showCupertinoDialog<void>(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: const Text('检查更新失败'),
          content: Text('$e'.replaceFirst('Exception: ', '')),
          actions: [
            CupertinoDialogAction(
              child: const Text('好'),
              onPressed: () => Navigator.pop(ctx),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _openGithubRepo() async {
    try {
      final opened = await AppUpdater.instance.openInBrowser(kGithubRepoUrl);
      if (opened || !mounted) return;
    } catch (_) {
      if (!mounted) return;
    }
    await showCupertinoDialog<void>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('无法打开浏览器'),
        content: const Text('请手动访问项目仓库：\n$kGithubRepoUrl'),
        actions: [
          CupertinoDialogAction(
            child: const Text('好'),
            onPressed: () => Navigator.pop(ctx),
          ),
        ],
      ),
    );
  }

  Widget _buildLanStatusBadge(
    BuildContext context,
    HybridState state, {
    bool compact = false,
  }) {
    final isDark = LiquidTokens.isDark(context);
    final isConnected = state.activeMode == ActiveMode.lanServer && state.connectedServerUrl != null;
    final isPinBlocked = state.pinAuthRequired;
    final isLanUnreachable = state.activeMode == ActiveMode.lanServer && state.connectedServerUrl == null;

    final Color dotColor;
    final String label;
    if (state.probing) {
      dotColor = LiquidTokens.accent(context);
      label = '探测中...';
    } else if (isConnected) {
      dotColor = isDark ? LiquidTokens.successDark : LiquidTokens.successLight;
      final ms = state.lanLatencyMs;
      label = compact
          ? (ms != null ? '局域网 ${ms}ms' : '已连局域网')
          : (ms != null ? '已连接局域网 · ${ms}ms' : '已连接局域网');
    } else if (isPinBlocked) {
      dotColor = isDark ? LiquidTokens.dangerDark : LiquidTokens.dangerLight;
      label = '需 PIN 解锁';
    } else if (isLanUnreachable) {
      dotColor = isDark ? LiquidTokens.dangerDark : LiquidTokens.dangerLight;
      label = '局域网未连通';
    } else {
      dotColor = LiquidTokens.accent(context);
      label = compact ? '直连' : '手机直连中';
    }

    return Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 10, vertical: compact ? 4 : 5),
      decoration: BoxDecoration(
        color: dotColor.withValues(alpha: isConnected ? 0.16 : 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: dotColor.withValues(alpha: 0.35), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (state.probing)
            const CupertinoActivityIndicator(radius: 5.5)
          else
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
            ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: compact ? 11.5 : 12,
              fontWeight: FontWeight.w600,
              color: isConnected || isPinBlocked || isLanUnreachable
                  ? dotColor
                  : LiquidTokens.muted(context),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(hybridControllerProvider.select((s) => s.settings));
    final activeMode = ref.watch(hybridControllerProvider.select((s) => s.activeMode));
    final probing = ref.watch(hybridControllerProvider.select((s) => s.probing));
    final lanLatencyMs = ref.watch(hybridControllerProvider.select((s) => s.lanLatencyMs));
    final connectedServerUrl = ref.watch(hybridControllerProvider.select((s) => s.connectedServerUrl));
    final pinAuthRequired = ref.watch(hybridControllerProvider.select((s) => s.pinAuthRequired));
    final acc = ref.watch(hybridControllerProvider.select((s) => s.account));
    final state = HybridState(
      settings: settings,
      activeMode: activeMode,
      probing: probing,
      lanLatencyMs: lanLatencyMs,
      connectedServerUrl: connectedServerUrl,
      pinAuthRequired: pinAuthRequired,
      account: acc,
    );
    final ctrl = ref.read(hybridControllerProvider.notifier);

    ref.listen<HybridSettings>(
      hybridControllerProvider.select((s) => s.settings),
      (prev, next) {
        if (prev?.serverUrl != next.serverUrl && _urlCtrl.text.isEmpty) {
          _urlCtrl.text = next.serverUrl;
        }
        if (prev?.panelToken != next.panelToken && _tokenCtrl.text.isEmpty) {
          _tokenCtrl.text = next.panelToken;
        }
        if (prev?.proxyUrl != next.proxyUrl && _proxyUrlCtrl.text.isEmpty) {
          _proxyUrlCtrl.text = next.proxyUrl;
        }
        if (prev?.proxyUsername != next.proxyUsername && _proxyUserCtrl.text.isEmpty) {
          _proxyUserCtrl.text = next.proxyUsername;
        }
        if (prev?.proxyPassword != next.proxyPassword && _proxyPassCtrl.text.isEmpty) {
          _proxyPassCtrl.text = next.proxyPassword;
        }
      },
    );

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: CustomScrollView(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          CupertinoSliverNavigationBar(
            largeTitle: const Text('我的与设置'),
            trailing: LiquidSpringControl(
              onTap: () => ctrl.probeAndSwitch(),
              child: _buildLanStatusBadge(context, state, compact: true),
            ),
            backgroundColor: LiquidTokens.tintedGlassFill(context),
            border: Border(bottom: BorderSide(color: LiquidTokens.separator(context), width: 0.5)),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 112),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 账号卡片
                  LiquidSolidCard(
                    padding: const EdgeInsets.all(18),
                    child: acc.isLoggedIn
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 48,
                                    height: 48,
                                    decoration: BoxDecoration(
                                      color: LiquidTokens.scene(context),
                                      shape: BoxShape.circle,
                                    ),
                                    alignment: Alignment.center,
                                    child: Text(
                                      acc.username.substring(0, 1).toUpperCase(),
                                      style: const TextStyle(
                                        color: CupertinoColors.white,
                                        fontSize: 20,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Flexible(
                                              child: Text(
                                                acc.username,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                                              ),
                                            ),
                                            if (acc.levelName.isNotEmpty) ...[
                                              const SizedBox(width: 6),
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: LiquidTokens.accentSoft(context),
                                                  borderRadius: BorderRadius.circular(999),
                                                ),
                                                child: Text(
                                                  'Lv.${acc.level} ${acc.levelName}',
                                                  style: TextStyle(
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.w600,
                                                    color: LiquidTokens.accentStrong(context),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          '金币 ${acc.coin} · ${state.activeMode == ActiveMode.lanServer ? "局域网同步" : "直连会话"}',
                                          style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 16),
                              Row(
                                children: [
                                  Expanded(
                                    child: LiquidSpringControl(
                                      onTap: _checkingIn ? null : _doCheckin,
                                      child: Container(
                                        height: 44,
                                        decoration: BoxDecoration(
                                          color: LiquidTokens.scene(context),
                                          borderRadius: BorderRadius.circular(999),
                                        ),
                                        alignment: Alignment.center,
                                        child: Text(
                                          _checkingIn ? '签到中...' : '每日签到',
                                          style: const TextStyle(
                                            color: CupertinoColors.white,
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  LiquidSpringControl(
                                    onTap: _openDailyCalendar,
                                    child: Container(
                                      height: 44,
                                      padding: const EdgeInsets.symmetric(horizontal: 14),
                                      decoration: BoxDecoration(
                                        color: LiquidTokens.elevated(context),
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      alignment: Alignment.center,
                                      child: Text(
                                        '签到日历',
                                        style: TextStyle(
                                          color: LiquidTokens.accentStrong(context),
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  LiquidSpringControl(
                                    onTap: () => ctrl.logout(),
                                    child: Container(
                                      height: 44,
                                      padding: const EdgeInsets.symmetric(horizontal: 18),
                                      decoration: BoxDecoration(
                                        color: LiquidTokens.elevated(context),
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      alignment: Alignment.center,
                                      child: const Text(
                                        '退出登录',
                                        style: TextStyle(
                                          color: CupertinoColors.systemRed,
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          )
                        : Row(
                            children: [
                              Container(
                                width: 46,
                                height: 46,
                                decoration: BoxDecoration(
                                  color: LiquidTokens.accentSoft(context),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  CupertinoIcons.person_fill,
                                  color: LiquidTokens.accentStrong(context),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('未登录 JM 账号', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                                    Text(
                                      '支持外出直连与局域网模式登录',
                                      style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                                    ),
                                  ],
                                ),
                              ),
                              LiquidSpringControl(
                                onTap: () => showAccountLoginSheet(context, ref),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                                  decoration: BoxDecoration(
                                    color: LiquidTokens.scene(context),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: const Text(
                                    '登录',
                                    style: TextStyle(
                                      color: CupertinoColors.white,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                  const SizedBox(height: 20),
                  Padding(
                    padding: const EdgeInsets.only(left: 12, bottom: 8),
                    child: Text(
                      '混合模式策略',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
                    ),
                  ),
                  LiquidSolidCard(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        LiquidSegmentedPill<ConnectionPreference>(
                          value: state.settings.preference,
                          items: const [
                            (value: ConnectionPreference.auto, label: '自动切换'),
                            (value: ConnectionPreference.lanOnly, label: '仅局域网'),
                            (value: ConnectionPreference.directOnly, label: '仅直连'),
                          ],
                          onChanged: (pref) => ctrl.updateSettings(state.settings.copyWith(preference: pref)),
                        ),
                        const SizedBox(height: 12),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(
                            color: LiquidTokens.elevated(context),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  _buildLanStatusBadge(context, state),
                                  if (state.connectedServerUrl != null) ...[
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        state.connectedServerUrl!,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        textAlign: TextAlign.right,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w500,
                                          color: LiquidTokens.muted(context),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                state.activeMode == ActiveMode.lanServer
                                    ? (state.connectedServerUrl != null
                                        ? '已连接局域网服务端（支持进度同步、发表评论与服务器缓存）'
                                        : (state.pinAuthRequired
                                            ? '局域网服务端已开启 PIN 锁，请扫码配对或验证 PIN Token'
                                            : '当前强制局域网模式，但未探测到服务端连通'))
                                    : (state.pinAuthRequired
                                        ? '检测到局域网服务端已开启 PIN 锁，完成解锁后即可切入局域网模式'
                                        : '当前为手机直连禁漫模式（外出自动直连，支持登录、收藏与签到）'),
                                style: TextStyle(fontSize: 12, height: 1.45, color: LiquidTokens.muted(context)),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Padding(
                    padding: const EdgeInsets.only(left: 12, right: 8, bottom: 8),
                    child: Row(
                      children: [
                        Text(
                          '局域网服务端地址',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
                        ),
                        const Spacer(),
                        if (state.activeMode == ActiveMode.lanServer && state.connectedServerUrl != null)
                          Text(
                            '● 已连通${state.lanLatencyMs != null ? " (${state.lanLatencyMs}ms)" : ""}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: LiquidTokens.isDark(context)
                                  ? LiquidTokens.successDark
                                  : LiquidTokens.successLight,
                            ),
                          ),
                      ],
                    ),
                  ),
                  LiquidSolidCard(
                    padding: EdgeInsets.zero,
                    child: Column(
                      children: [
                        CupertinoTextFormFieldRow(
                          prefix: const Text('地址'),
                          controller: _urlCtrl,
                          placeholder: 'http://192.168.1.10:8800',
                        ),
                        Container(height: 0.7, color: LiquidTokens.separator(context)),
                        CupertinoTextFormFieldRow(
                          prefix: const Text('Token'),
                          controller: _tokenCtrl,
                          placeholder: '可选（开启 PIN 时填写）',
                        ),
                        Container(height: 0.7, color: LiquidTokens.separator(context)),
                        CupertinoListTile(
                          title: Text(
                            state.probing ? '正在探测连接...' : '保存并探测连接',
                            style: TextStyle(
                              color: LiquidTokens.accentStrong(context),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          onTap: () async {
                            final nextUrl = _urlCtrl.text.trim();
                            final nextToken = _tokenCtrl.text.trim();
                            final nextPref = state.settings.preference == ConnectionPreference.directOnly
                                ? ConnectionPreference.auto
                                : state.settings.preference;
                            await ctrl.updateSettings(
                              state.settings.copyWith(
                                serverUrl: nextUrl,
                                panelToken: nextToken,
                                preference: nextPref,
                              ),
                            );
                            final probe = await ctrl.probeAndSwitch();
                            await _showProbeOutcomeDialog(
                              probe: probe,
                              targetUrl: nextUrl,
                              nextPreference: nextPref,
                            );
                          },
                        ),
                        Container(height: 0.7, color: LiquidTokens.separator(context)),
                        CupertinoListTile(
                          title: Text(
                            '扫码配对局域网服务端',
                            style: TextStyle(
                              color: LiquidTokens.accentStrong(context),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: const Text('扫描 Web 设置页中的配对二维码一键连接'),
                          trailing: Icon(
                            CupertinoIcons.qrcode_viewfinder,
                            size: 20,
                            color: LiquidTokens.accentStrong(context),
                          ),
                          onTap: _scanPairingQr,
                        ),
                        Container(height: 0.7, color: LiquidTokens.separator(context)),
                        CupertinoListTile(
                          title: Text(
                            '粘贴配对串快速导入',
                            style: TextStyle(
                              color: LiquidTokens.accentStrong(context),
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          subtitle: const Text('从 Web 设置页复制 jmlis:// 配对串一键填入'),
                          onTap: _importPairingUri,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Padding(
                    padding: const EdgeInsets.only(left: 12, bottom: 8),
                    child: Text(
                      'App 网络代理（直连模式）',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
                    ),
                  ),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _proxyUrlCtrl,
                    builder: (context, proxyVal, _) {
                      final parsedProxy = parseProxyConfig(
                        proxyVal.text,
                        username: _proxyUserCtrl.text,
                        password: _proxyPassCtrl.text,
                      );
                      final proxyReady = parsedProxy != null;
                      final switchChecked = state.settings.proxyEnabled && proxyReady;
                      return LiquidSolidCard(
                        padding: EdgeInsets.zero,
                        child: Column(
                          children: [
                            CupertinoListTile(
                              title: const Text('启用 App 代理'),
                              subtitle: Text(
                                state.settings.proxyEnabled && parsedProxy != null
                                    ? '已开启：${parsedProxy.scheme}://${parsedProxy.host}:${parsedProxy.port}（内网自动直连）'
                                    : proxyReady
                                        ? '已关闭（当前直连，已填代理配置已保留）'
                                        : '请先填写完整代理地址与端口后再开启',
                              ),
                              onTap: proxyReady
                                  ? null
                                  : () {
                                      showCupertinoDialog(
                                        context: context,
                                        builder: (ctx) => CupertinoAlertDialog(
                                          title: const Text('未填写完整配置'),
                                          content: const Text(
                                            '请先填写完整有效的代理地址与端口（如 http://127.0.0.1:7890 或 socks5://127.0.0.1:7891）后再开启代理开关。',
                                          ),
                                          actions: [
                                            CupertinoDialogAction(
                                              child: const Text('好'),
                                              onPressed: () => Navigator.pop(ctx),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                              trailing: CupertinoSwitch(
                                value: switchChecked,
                                onChanged: !proxyReady
                                    ? null
                                    : (nextEnabled) async {
                                        await ctrl.updateSettings(
                                          state.settings.copyWith(
                                            proxyEnabled: nextEnabled,
                                            proxyUrl: _proxyUrlCtrl.text.trim(),
                                            proxyUsername: _proxyUserCtrl.text.trim(),
                                            proxyPassword: _proxyPassCtrl.text,
                                          ),
                                        );
                                      },
                              ),
                            ),
                            Container(height: 0.7, color: LiquidTokens.separator(context)),
                            CupertinoTextFormFieldRow(
                              prefix: const Text('代理地址'),
                              controller: _proxyUrlCtrl,
                              placeholder: 'http://127.0.0.1:7890',
                              keyboardType: TextInputType.url,
                              autocorrect: false,
                            ),
                            Container(height: 0.7, color: LiquidTokens.separator(context)),
                            CupertinoTextFormFieldRow(
                              prefix: const Text('用户名'),
                              controller: _proxyUserCtrl,
                              placeholder: '可选（无认证留空）',
                              autocorrect: false,
                            ),
                            Container(height: 0.7, color: LiquidTokens.separator(context)),
                            Row(
                              children: [
                                Expanded(
                                  child: CupertinoTextFormFieldRow(
                                    prefix: const Text('密码'),
                                    controller: _proxyPassCtrl,
                                    obscureText: _obscureProxyPass,
                                    placeholder: '可选（自动处理特殊字符）',
                                    autocorrect: false,
                                  ),
                                ),
                                CupertinoButton(
                                  padding: const EdgeInsets.only(right: 12),
                                  minimumSize: const Size(32, 32),
                                  onPressed: () => setState(() => _obscureProxyPass = !_obscureProxyPass),
                                  child: Icon(
                                    _obscureProxyPass ? CupertinoIcons.eye : CupertinoIcons.eye_slash,
                                    size: 18,
                                    color: LiquidTokens.muted(context),
                                  ),
                                ),
                              ],
                            ),
                            Container(height: 0.7, color: LiquidTokens.separator(context)),
                            CupertinoListTile(
                              title: Text(
                                _testingProxy ? '正在测试代理连通性...' : '测试代理连通',
                                style: TextStyle(
                                  color: proxyReady
                                      ? LiquidTokens.accentStrong(context)
                                      : LiquidTokens.muted(context),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              trailing: _testingProxy ? const CupertinoActivityIndicator() : null,
                              onTap: _testingProxy
                                  ? null
                                  : () async {
                                      final parsed = parseProxyConfig(
                                        _proxyUrlCtrl.text,
                                        username: _proxyUserCtrl.text,
                                        password: _proxyPassCtrl.text,
                                      );
                                      if (parsed == null) {
                                        showCupertinoDialog(
                                          context: this.context,
                                          builder: (ctx) => CupertinoAlertDialog(
                                            title: const Text('无法测试'),
                                            content: const Text(
                                              '请先填写完整有效的代理地址与端口（如 http://127.0.0.1:7890 或 socks5://127.0.0.1:7891）后再测试。',
                                            ),
                                            actions: [
                                              CupertinoDialogAction(
                                                child: const Text('好'),
                                                onPressed: () => Navigator.pop(ctx),
                                              ),
                                            ],
                                          ),
                                        );
                                        return;
                                      }
                                      setState(() => _testingProxy = true);
                                      final res = await AppProxyManager.instance.probeProxy(parsed);
                                      if (!mounted) return;
                                      setState(() => _testingProxy = false);
                                      showCupertinoDialog(
                                        context: this.context,
                                        builder: (ctx) => CupertinoAlertDialog(
                                          title: Text(res.reachable ? '测试通过' : '连通失败'),
                                          content: Text(res.message),
                                          actions: [
                                            CupertinoDialogAction(
                                              child: const Text('好'),
                                              onPressed: () => Navigator.pop(ctx),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                            ),
                            Container(height: 0.7, color: LiquidTokens.separator(context)),
                            CupertinoListTile(
                              title: Text(
                                '保存代理配置',
                                style: TextStyle(
                                  color: LiquidTokens.accentStrong(context),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              onTap: () async {
                                final rawUrl = _proxyUrlCtrl.text.trim();
                                final parsed = parseProxyConfig(
                                  rawUrl,
                                  username: _proxyUserCtrl.text,
                                  password: _proxyPassCtrl.text,
                                );
                                if (rawUrl.isNotEmpty && parsed == null) {
                                  showCupertinoDialog(
                                    context: context,
                                    builder: (ctx) => CupertinoAlertDialog(
                                      title: const Text('代理地址格式无效'),
                                      content: const Text(
                                        '请使用 http://IP:端口 或 socks5://IP:端口（需包含 1-65535 有效端口），或 http://用户名:密码@代理IP:端口。',
                                      ),
                                      actions: [
                                        CupertinoDialogAction(
                                          child: const Text('好'),
                                          onPressed: () => Navigator.pop(ctx),
                                        ),
                                      ],
                                    ),
                                  );
                                  return;
                                }
                                final ParsedProxyConfig? activeProxy =
                                    state.settings.proxyEnabled ? parsed : null;
                                await ctrl.updateSettings(
                                  state.settings.copyWith(
                                    proxyEnabled: activeProxy != null,
                                    proxyUrl: rawUrl,
                                    proxyUsername: _proxyUserCtrl.text.trim(),
                                    proxyPassword: _proxyPassCtrl.text,
                                  ),
                                );
                                if (!mounted) return;
                                showCupertinoDialog(
                                  context: this.context,
                                  builder: (ctx) => CupertinoAlertDialog(
                                    title: const Text('代理配置已保存'),
                                    content: Text(
                                      activeProxy != null
                                          ? '已启用代理：${activeProxy.scheme}://${activeProxy.host}:${activeProxy.port}'
                                          : '配置已保存；当前代理开关为关闭状态（仍走直连）。',
                                    ),
                                    actions: [
                                      CupertinoDialogAction(
                                        child: const Text('好'),
                                        onPressed: () => Navigator.pop(ctx),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: Text(
                      '支持 HTTP（含 Basic/Digest 账密认证）与 SOCKS5 代理，也支持直接粘贴 http://用户名:密码@代理IP:端口；关闭开关将恢复直连并保留配置。LAN 服务端与内网地址自动直连。',
                      style: TextStyle(fontSize: 11.5, height: 1.45, color: LiquidTokens.muted(context)),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Padding(
                    padding: const EdgeInsets.only(left: 12, bottom: 8),
                    child: Text(
                      '内容屏蔽词 / 标签黑名单',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
                    ),
                  ),
                  LiquidSolidCard(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: CupertinoTextField(
                                controller: _blockTagCtrl,
                                placeholder: '输入需屏蔽的标签或关键词...',
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                                decoration: BoxDecoration(
                                  color: LiquidTokens.elevated(context),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                onSubmitted: (val) {
                                  if (val.trim().isNotEmpty) {
                                    ctrl.addBlockedTag(val);
                                    _blockTagCtrl.clear();
                                  }
                                },
                              ),
                            ),
                            const SizedBox(width: 8),
                            CupertinoButton(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                              color: LiquidTokens.scene(context),
                              borderRadius: BorderRadius.circular(999),
                              onPressed: () {
                                final clean = _blockTagCtrl.text.trim();
                                if (clean.isEmpty) return;
                                ctrl.addBlockedTag(clean);
                                _blockTagCtrl.clear();
                              },
                              child: const Text('添加', style: TextStyle(color: CupertinoColors.white, fontSize: 13)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        if (state.settings.blockedTags.isEmpty)
                          Text(
                            '当前未设置屏蔽词（连入局域网后将与电脑端自动合并同步）',
                            style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                          )
                        else
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final tag in state.settings.blockedTags)
                                GestureDetector(
                                  onTap: () => ctrl.removeBlockedTag(tag),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: LiquidTokens.elevated(context),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(color: LiquidTokens.separator(context)),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(tag, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500)),
                                        const SizedBox(width: 5),
                                        Icon(CupertinoIcons.xmark, size: 12, color: LiquidTokens.muted(context)),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Padding(
                    padding: const EdgeInsets.only(left: 12, bottom: 8),
                    child: Text(
                      '外观与关于',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
                    ),
                  ),
                  LiquidSolidCard(
                    padding: EdgeInsets.zero,
                    child: Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('外观主题', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                              const SizedBox(height: 8),
                              LiquidSegmentedPill<AppThemeMode>(
                                value: state.settings.themeMode,
                                items: const [
                                  (value: AppThemeMode.system, label: '跟随系统'),
                                  (value: AppThemeMode.light, label: '浅色'),
                                  (value: AppThemeMode.dark, label: '深色'),
                                ],
                                onChanged: (m) => ctrl.updateSettings(state.settings.copyWith(themeMode: m)),
                              ),
                            ],
                          ),
                        ),
                        Container(height: 0.7, color: LiquidTokens.separator(context)),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('封面隐私模式', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                              const SizedBox(height: 2),
                              Text(
                                '模糊模式支持点击封面临时预览',
                                style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                              ),
                              const SizedBox(height: 8),
                              LiquidSegmentedPill<CoverPrivacyMode>(
                                value: state.settings.coverPrivacyMode,
                                items: const [
                                  (value: CoverPrivacyMode.show, label: '显示'),
                                  (value: CoverPrivacyMode.blur, label: '模糊'),
                                  (value: CoverPrivacyMode.hide, label: '隐藏'),
                                ],
                                onChanged: (p) => ctrl.updateSettings(state.settings.copyWith(coverPrivacyMode: p)),
                              ),
                            ],
                          ),
                        ),
                        Container(height: 0.7, color: LiquidTokens.separator(context)),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('默认阅读模式', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                              const SizedBox(height: 8),
                              LiquidSegmentedPill<MobileReaderMode>(
                                value: state.settings.readerMode,
                                items: const [
                                  (value: MobileReaderMode.vertical, label: '条漫'),
                                  (value: MobileReaderMode.singleLtr, label: '左→右'),
                                  (value: MobileReaderMode.singleRtl, label: '日漫'),
                                  (value: MobileReaderMode.doublePage, label: '双页'),
                                ],
                                onChanged: (rm) => ctrl.updateSettings(state.settings.copyWith(readerMode: rm)),
                              ),
                            ],
                          ),
                        ),
                        Container(height: 0.7, color: LiquidTokens.separator(context)),
                        CupertinoListTile(
                          title: const Text('阅读器预加载页数'),
                          subtitle: const Text('提前下载并解密后续页面，减少翻页等待'),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              CupertinoButton(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                onPressed: state.settings.preloadCount <= 1
                                    ? null
                                    : () => ctrl.updateSettings(
                                          state.settings.copyWith(preloadCount: state.settings.preloadCount - 1),
                                        ),
                                child: const Icon(CupertinoIcons.minus_circle, size: 22),
                              ),
                              SizedBox(
                                width: 28,
                                child: Text(
                                  '${state.settings.preloadCount}',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                                ),
                              ),
                              CupertinoButton(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                onPressed: state.settings.preloadCount >= 20
                                    ? null
                                    : () => ctrl.updateSettings(
                                          state.settings.copyWith(preloadCount: state.settings.preloadCount + 1),
                                        ),
                                child: const Icon(CupertinoIcons.plus_circle, size: 22),
                              ),
                            ],
                          ),
                        ),
                        Container(height: 0.7, color: LiquidTokens.separator(context)),
                        CupertinoListTile(
                          title: const Text('启动时自动检查更新'),
                          subtitle: const Text('自动检索 GitHub Releases 最新版本并提示更新'),
                          trailing: CupertinoSwitch(
                            value: state.settings.autoCheckUpdates,
                            onChanged: (enabled) => ctrl.updateSettings(
                              state.settings.copyWith(autoCheckUpdates: enabled),
                            ),
                          ),
                        ),
                        Container(height: 0.7, color: LiquidTokens.separator(context)),
                        CupertinoListTile(
                          title: const Text('检查应用更新'),
                          subtitle: Text(
                            state.checkingUpdate
                                ? '正在检索 GitHub Releases...'
                                : (state.latestRelease?.hasUpdate == true
                                    ? '发现新版本 ${state.latestRelease!.tagName}，点击下载并安装'
                                    : '从 GitHub Releases 检查并下载新版 APK'),
                          ),
                          trailing: state.checkingUpdate
                              ? const CupertinoActivityIndicator()
                              : (state.latestRelease?.hasUpdate == true
                                  ? Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: CupertinoColors.systemRed,
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      child: const Text(
                                        '新版本',
                                        style: TextStyle(
                                          color: CupertinoColors.white,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    )
                                  : const CupertinoListTileChevron()),
                          onTap: state.checkingUpdate ? null : _checkUpdates,
                        ),
                        Container(height: 0.7, color: LiquidTokens.separator(context)),
                        CupertinoListTile(
                          leading: ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Image.asset('assets/icon/app_icon.png', width: 28, height: 28),
                          ),
                          title: const Text('JMlis'),
                          subtitle: const Text('v$kAppVersion · 好用请给作者点个 Star ~'),
                          trailing: CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            color: LiquidTokens.elevated(context),
                            borderRadius: BorderRadius.circular(999),
                            onPressed: _openGithubRepo,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  CupertinoIcons.star_fill,
                                  size: 14,
                                  color: CupertinoColors.systemYellow,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  '去点 Star',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: LiquidTokens.ink(context),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DailyCalendarSheet extends StatefulWidget {
  final Future<DailyCheckinInfo> Function() loadDaily;
  final Future<CheckinResult> Function() onCheckin;

  const _DailyCalendarSheet({required this.loadDaily, required this.onCheckin});

  @override
  State<_DailyCalendarSheet> createState() => _DailyCalendarSheetState();
}

class _DailyCalendarSheetState extends State<_DailyCalendarSheet> {
  DailyCheckinInfo? _info;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  String? _toast;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final info = await widget.loadDaily();
      if (mounted) setState(() => _info = info);
    } catch (e) {
      if (mounted) setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _doSign() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _toast = null;
    });
    try {
      final res = await widget.onCheckin();
      if (mounted) {
        setState(() => _toast = res.message);
      }
      await _fetch();
    } catch (e) {
      if (mounted) {
        setState(() => _toast = '$e'.replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    return ClipRRect(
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
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    info?.eventName ?? '每日签到日历',
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                  CupertinoButton(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(32, 32),
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('完成'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Center(child: CupertinoActivityIndicator()),
                )
              else if (_error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  child: Text('加载失败：$_error', style: const TextStyle(color: CupertinoColors.systemRed)),
                )
              else if (info != null) ...[
                LiquidSolidCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            '本月已打卡 ${info.streakDays} 天',
                            style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                          ),
                          if (info.progressText.isNotEmpty)
                            Text(
                              '进度 ${info.progressText}',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: LiquidTokens.accentStrong(context),
                              ),
                            ),
                        ],
                      ),
                      if (info.threeDaysCoin.isNotEmpty || info.sevenDaysCoin.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          [
                            if (info.threeDaysCoin.isNotEmpty)
                              '满3天 +${info.threeDaysCoin}金币/+${info.threeDaysExp}经验',
                            if (info.sevenDaysCoin.isNotEmpty)
                              '满7天 +${info.sevenDaysCoin}金币/+${info.sevenDaysExp}经验',
                          ].join(' · '),
                          style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(context)),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: GridView.builder(
                    shrinkWrap: true,
                    itemCount: info.days.length,
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 7,
                      mainAxisSpacing: 6,
                      crossAxisSpacing: 6,
                      childAspectRatio: 1,
                    ),
                    itemBuilder: (ctx, idx) {
                      final d = info.days[idx];
                      final isSigned = d.signed == true;
                      return Container(
                        decoration: BoxDecoration(
                          color: isSigned
                              ? LiquidTokens.scene(ctx)
                              : LiquidTokens.solid(ctx),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: d.bonus
                                ? LiquidTokens.accentStrong(ctx)
                                : LiquidTokens.separator(ctx),
                            width: d.bonus ? 1.5 : 0.8,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              d.label.isNotEmpty ? d.label : '${d.day}',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: isSigned ? CupertinoColors.white : LiquidTokens.ink(ctx),
                              ),
                            ),
                            if (isSigned)
                              const Icon(CupertinoIcons.check_mark, size: 10, color: CupertinoColors.white)
                            else if (d.bonus)
                              Text(
                                '奖',
                                style: TextStyle(fontSize: 9, color: LiquidTokens.accentStrong(ctx)),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                if (_toast != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _toast!,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12.5, color: LiquidTokens.accentStrong(context)),
                  ),
                ],
                const SizedBox(height: 14),
                LiquidSpringControl(
                  onTap: (_busy || info.checkedInToday) ? null : _doSign,
                  child: Container(
                    height: 46,
                    decoration: BoxDecoration(
                      color: info.checkedInToday
                          ? LiquidTokens.elevated(context)
                          : LiquidTokens.scene(context),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      info.checkedInToday
                          ? '今日已完成打卡'
                          : (_busy ? '签到中...' : '立即打卡签到'),
                      style: TextStyle(
                        color: info.checkedInToday ? LiquidTokens.muted(context) : CupertinoColors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 14.5,
                      ),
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
