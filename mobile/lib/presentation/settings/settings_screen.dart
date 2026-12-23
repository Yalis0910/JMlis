import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../core/network/app_proxy.dart';
import '../../core/network/app_updater.dart';
import '../../core/network/pairing_uri.dart';
import '../../core/security/app_lock_service.dart';
import '../../core/storage/media_disk_cache.dart';
import '../../core/storage/swr_snapshot_store.dart';
import '../../data/models/comic_models.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../../data/sources/comic_data_source.dart';
import '../../data/sources/direct_jm_source.dart';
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
  late TextEditingController _commentBlockCtrl;
  late TextEditingController _localFavTagCtrl;
  bool _obscureProxyPass = true;
  bool _testingProxy = false;
  bool _probingDomains = false;
  bool _checkingIn = false;
  bool _clearingCache = false;
  bool _appLockBusy = false;
  bool _hasCustomDomainState = false;
  MediaCacheStats? _mediaCacheStats;
  ({List<String> api, List<String> image}) _customDomains = (api: const [], image: const []);
  ({List<String> api, List<String> image})? _domainSnapshot;
  ({List<DirectDomainProbeResult> api, List<DirectDomainProbeResult> image})? _domainProbe;
  String _tab = 'account';
  BlockRuleScope _blockScope = BlockRuleScope.all;
  bool _blockExact = false;
  BlockRuleScope? _blockFilterScope;

  void _showNotice(String message) {
    if (!mounted) return;
    final i18n = ref.read(appI18nProvider);
    showCupertinoDialog<void>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        content: Text(message),
        actions: [
          CupertinoDialogAction(
            child: Text(i18n.s.ok),
            onPressed: () => Navigator.pop(ctx),
          ),
        ],
      ),
    );
  }

  Future<void> _refreshDirectDomains() async {
    final direct = ref.read(hybridControllerProvider.notifier).directSource;
    final snap = await direct.getDomainSnapshot();
    final status = await direct.getDomainStatus();
    final custom = await direct.getCustomDomains();
    final cacheStats = await MediaDiskCache.instance.getStats();
    if (mounted) {
      setState(() {
        _domainSnapshot = snap;
        _customDomains = custom;
        _mediaCacheStats = cacheStats;
        _hasCustomDomainState = status.pinnedApi.isNotEmpty ||
            status.pinnedImage.isNotEmpty ||
            status.demotedApi.isNotEmpty ||
            status.demotedImage.isNotEmpty ||
            custom.api.isNotEmpty ||
            custom.image.isNotEmpty;
      });
    }
  }

  Future<void> _promptAddCustomDomain() async {
    final i18n = ref.read(appI18nProvider);
    final inputCtrl = TextEditingController();
    var kind = 'api';
    final submitted = await showCupertinoDialog<({String kind, String host})>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => CupertinoAlertDialog(
          title: Text(i18n.s.customDomainInputTitle),
          content: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CupertinoSlidingSegmentedControl<String>(
                  groupValue: kind,
                  children: {
                    'api': Text('API', style: const TextStyle(fontSize: 12)),
                    'image': Text('CDN', style: const TextStyle(fontSize: 12)),
                  },
                  onValueChanged: (v) {
                    if (v != null) setDialogState(() => kind = v);
                  },
                ),
                const SizedBox(height: 10),
                CupertinoTextField(
                  controller: inputCtrl,
                  placeholder: i18n.s.customDomainInputHint,
                  autocorrect: false,
                  textInputAction: TextInputAction.done,
                ),
              ],
            ),
          ),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(ctx),
              child: Text(i18n.s.cancel),
            ),
            CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: () => Navigator.pop(ctx, (kind: kind, host: inputCtrl.text.trim())),
              child: Text(i18n.s.ok),
            ),
          ],
        ),
      ),
    );
    Future<void>.delayed(const Duration(milliseconds: 400), inputCtrl.dispose);
    if (submitted == null || submitted.host.isEmpty || !mounted) return;
    try {
      final direct = ref.read(hybridControllerProvider.notifier).directSource;
      await direct.addCustomDomain(kind: submitted.kind, host: submitted.host);
      await _refreshDirectDomains();
      if (!mounted) return;
      _showNotice(i18n.s.customDomainAdded);
    } on ArgumentError {
      if (!mounted) return;
      _showNotice(i18n.s.customDomainInvalid);
    } catch (e) {
      if (!mounted) return;
      _showNotice('$e');
    }
  }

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
    _commentBlockCtrl = TextEditingController();
    _localFavTagCtrl = TextEditingController();
    Future.microtask(_refreshDirectDomains);
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _tokenCtrl.dispose();
    _proxyUrlCtrl.dispose();
    _proxyUserCtrl.dispose();
    _proxyPassCtrl.dispose();
    _blockTagCtrl.dispose();
    _commentBlockCtrl.dispose();
    _localFavTagCtrl.dispose();
    super.dispose();
  }

  Future<void> _doCheckin() async {
    if (_checkingIn) return;
    final i18n = ref.read(appI18nProvider);
    setState(() => _checkingIn = true);
    try {
      final res = await ref.read(hybridControllerProvider.notifier).dailyCheckin();
      if (mounted) {
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: Text(res.alreadyCheckedIn ? i18n.s.checkinAlreadyTitle : i18n.s.checkinSuccessTitle),
            content: Text(i18n.td(res.message)),
            actions: [CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx))],
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        final expired = isSessionExpiredError(e);
        showCupertinoDialog(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: Text(expired ? i18n.s.sessionExpiredTitle : i18n.s.checkinFailedTitle),
            content: Text(expired ? i18n.s.sessionExpiredMessage : '$e'.replaceFirst('Exception: ', '')),
            actions: [
              CupertinoDialogAction(child: Text(expired ? i18n.s.cancel : i18n.s.ok), onPressed: () => Navigator.pop(ctx)),
              if (expired)
                CupertinoDialogAction(
                  isDefaultAction: true,
                  onPressed: () async {
                    Navigator.pop(ctx);
                    if (!mounted) return;
                    final ok = await showAccountLoginSheet(context, ref);
                    if (ok && mounted) {
                      await _doCheckin();
                    }
                  },
                  child: Text(i18n.s.reloginNow),
                ),
            ],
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
    final i18n = ref.read(appI18nProvider);
    if (probe.pinAuthFailed) {
      await showCupertinoDialog<void>(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: Text(i18n.s.pinRequiredTitle),
          content: Text(probe.message),
          actions: [
            CupertinoDialogAction(
              child: Text(i18n.s.cancel),
              onPressed: () => Navigator.pop(ctx),
            ),
            CupertinoDialogAction(
              isDefaultAction: true,
              child: Text(i18n.s.enterPinUnlock),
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
        ? (isPairing ? i18n.s.pairingSuccessTitle : i18n.s.connSuccessTitle)
        : (isPairing ? i18n.s.configImportedTitle : i18n.s.probeResultTitle);
    final detail = probe.lanReachable && probe.matchedUrl.isNotEmpty
        ? i18n.fmt(i18n.s.currentEffectiveAddrTpl, {'msg': probe.message, 'url': probe.matchedUrl})
        : probe.message;
    await showCupertinoDialog<void>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(title),
        content: Text(detail),
        actions: [
          CupertinoDialogAction(
            child: Text(i18n.s.ok),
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
    final i18n = ref.read(appI18nProvider);
    final pinCtrl = TextEditingController();
    final pin = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.enterLanPinTitle),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                i18n.fmt(i18n.s.lanPinPromptTpl, {'url': serverUrl}),
                style: const TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 10),
              CupertinoTextField(
                controller: pinCtrl,
                placeholder: i18n.s.enterPinPlaceholder,
                obscureText: true,
                keyboardType: TextInputType.number,
                autofocus: true,
              ),
            ],
          ),
        ),
        actions: [
          CupertinoDialogAction(
            child: Text(i18n.s.cancel),
            onPressed: () => Navigator.pop(ctx),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            child: Text(i18n.s.unlockAndConnect),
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
          title: Text(i18n.s.unlockFailedTitle),
          content: Text('$e'.replaceFirst('Exception: ', '')),
          actions: [
            CupertinoDialogAction(
              child: Text(i18n.s.ok),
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
      final i18n = ref.read(appI18nProvider);
      await showCupertinoDialog<void>(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: Text(i18n.s.pairingConnFailedTitle),
          content: Text(
            i18n.fmt(i18n.s.pairingConnFailedMsgTpl, {
              'urls': config.candidateUrls.join('、'),
              'prev': prevUrl,
            }),
          ),
          actions: [
            CupertinoDialogAction(
              child: Text(i18n.s.replaceWithImported),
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
              child: Text(i18n.s.keepOriginalAddr),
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
    final i18n = ref.read(appI18nProvider);
    final pairCtrl = TextEditingController();
    final raw = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.importPairingTitle),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: CupertinoTextField(
            controller: pairCtrl,
            placeholder: i18n.s.importPairingPlaceholder,
            autofocus: true,
          ),
        ),
        actions: [
          CupertinoDialogAction(
            child: Text(i18n.s.cancel),
            onPressed: () => Navigator.pop(ctx),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            child: Text(i18n.s.importAndConnect),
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
          title: Text(i18n.s.invalidFormatTitle),
          content: Text(i18n.s.invalidPairingMsg),
          actions: [
            CupertinoDialogAction(child: Text(i18n.s.ok), onPressed: () => Navigator.pop(ctx)),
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
    final i18n = ref.read(appI18nProvider);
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
            title: Text(i18n.s.alreadyLatestTitle),
            content: Text(i18n.fmt(i18n.s.alreadyLatestMsgTpl, {'cur': kAppVersion, 'tag': info.tagName})),
            actions: [
              CupertinoDialogAction(
                child: Text(i18n.s.ok),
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
          title: Text(i18n.s.checkUpdateFailedTitle),
          content: Text('$e'.replaceFirst('Exception: ', '')),
          actions: [
            CupertinoDialogAction(
              child: Text(i18n.s.ok),
              onPressed: () => Navigator.pop(ctx),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _openGithubRepo() async {
    final i18n = ref.read(appI18nProvider);
    try {
      final opened = await AppUpdater.instance.openInBrowser(kGithubRepoUrl);
      if (opened || !mounted) return;
    } catch (_) {
      if (!mounted) return;
    }
    await showCupertinoDialog<void>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.cannotOpenBrowserTitle),
        content: Text(i18n.fmt(i18n.s.manualVisitRepoTpl, {'url': kGithubRepoUrl})),
        actions: [
          CupertinoDialogAction(
            child: Text(i18n.s.ok),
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
    final i18n = ref.watch(appI18nProvider);
    final isDark = LiquidTokens.isDark(context);
    final isConnected = state.activeMode == ActiveMode.lanServer && state.connectedServerUrl != null;
    final isPinBlocked = state.pinAuthRequired;
    final isLanUnreachable = state.activeMode == ActiveMode.lanServer && state.connectedServerUrl == null;

    final Color dotColor;
    final String label;
    if (state.probing) {
      dotColor = LiquidTokens.accent(context);
      label = i18n.s.statusProbing;
    } else if (isConnected) {
      dotColor = isDark ? LiquidTokens.successDark : LiquidTokens.successLight;
      final ms = state.lanLatencyMs;
      label = compact
          ? (ms != null ? i18n.fmt(i18n.s.statusLanCompactMsTpl, {'ms': ms}) : i18n.s.statusLanCompact)
          : (ms != null ? i18n.fmt(i18n.s.statusLanFullMsTpl, {'ms': ms}) : i18n.s.statusLanFull);
    } else if (isPinBlocked) {
      dotColor = isDark ? LiquidTokens.dangerDark : LiquidTokens.dangerLight;
      label = i18n.s.statusNeedPin;
    } else if (isLanUnreachable) {
      dotColor = isDark ? LiquidTokens.dangerDark : LiquidTokens.dangerLight;
      label = i18n.s.statusLanUnreachable;
    } else {
      dotColor = LiquidTokens.accent(context);
      label = compact ? i18n.s.statusDirectCompact : i18n.s.statusDirectFull;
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
    final checkingUpdate = ref.watch(hybridControllerProvider.select((s) => s.checkingUpdate));
    final latestRelease = ref.watch(hybridControllerProvider.select((s) => s.latestRelease));
    final acc = ref.watch(hybridControllerProvider.select((s) => s.account));
    final state = HybridState(
      settings: settings,
      activeMode: activeMode,
      probing: probing,
      lanLatencyMs: lanLatencyMs,
      connectedServerUrl: connectedServerUrl,
      pinAuthRequired: pinAuthRequired,
      checkingUpdate: checkingUpdate,
      latestRelease: latestRelease,
      account: acc,
    );
    final i18n = ref.watch(appI18nProvider);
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

    final tabItems = [
      (value: 'account', label: i18n.s.settingsTabAccount),
      (value: 'blacklist', label: i18n.s.settingsTabBlacklist),
      (value: 'appearance', label: i18n.s.settingsTabAppearance),
      (value: 'lan', label: i18n.s.settingsTabLan),
      (value: 'proxy', label: i18n.s.settingsTabProxy),
    ];

    return CupertinoPageScaffold(
      backgroundColor: LiquidTokens.canvas(context),
      child: CustomScrollView(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          CupertinoSliverNavigationBar(
            largeTitle: Text(i18n.s.settingsTitle),
            trailing: LiquidSpringControl(
              onTap: () => ctrl.probeAndSwitch(),
              child: _buildLanStatusBadge(context, state, compact: true),
            ),
            backgroundColor: LiquidTokens.tintedGlassFill(context),
            border: Border(bottom: BorderSide(color: LiquidTokens.separator(context), width: 0.5)),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: LiquidEditorialTabBar<String>(
                value: _tab,
                items: tabItems,
                dotValues: {
                  if (latestRelease?.hasUpdate == true) 'account',
                },
                onChanged: (val) => setState(() => _tab = val),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 112),
              child: switch (_tab) {
                'blacklist' => _buildBlacklistTab(context, state, i18n, ctrl),
                'appearance' => _buildAppearanceTab(context, state, i18n, ctrl),
                'lan' => _buildLanTab(context, state, i18n, ctrl),
                'proxy' => _buildProxyTab(context, state, i18n, ctrl),
                _ => _buildAccountTab(context, state, acc, i18n, ctrl),
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAccountTab(
    BuildContext context,
    HybridState state,
    UserAccountStatus acc,
    AppI18n i18n,
    HybridController ctrl,
  ) {
    final avatarInitial = acc.username.isNotEmpty ? acc.username.substring(0, 1).toUpperCase() : 'J';
    return Column(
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
                            avatarInitial,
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
                                        'Lv.${acc.level} ${i18n.td(acc.levelName)}',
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
                                i18n.fmt(i18n.s.coinLabelTpl, {
                                  'coin': acc.coin,
                                  'channel': state.activeMode == ActiveMode.lanServer
                                      ? i18n.s.channelLanSync
                                      : i18n.s.channelDirectSession,
                                }),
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
                                _checkingIn ? i18n.s.checkingIn : i18n.s.dailyCheckin,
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
                              i18n.s.dailyCalendar,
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
                            child: Text(
                              i18n.s.logout,
                              style: const TextStyle(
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
                          Text(i18n.s.notLoggedInTitle, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                          Text(
                            i18n.s.notLoggedInDesc,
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
                        child: Text(
                          i18n.s.login,
                          style: const TextStyle(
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
            i18n.s.sectionUpdatesAndAbout,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
          ),
        ),
        LiquidSolidCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              CupertinoListTile(
                title: Text(i18n.s.autoCheckUpdatesTitle),
                subtitle: Text(i18n.s.autoCheckUpdatesSub),
                trailing: CupertinoSwitch(
                  value: state.settings.autoCheckUpdates,
                  onChanged: (enabled) => ctrl.updateSettings(
                    state.settings.copyWith(autoCheckUpdates: enabled),
                  ),
                ),
              ),
              Container(height: 0.7, color: LiquidTokens.separator(context)),
              CupertinoListTile(
                title: Text(i18n.s.checkAppUpdateTitle),
                subtitle: Text(
                  state.checkingUpdate
                      ? i18n.s.checkingUpdatesSub
                      : (state.latestRelease?.hasUpdate == true
                          ? i18n.fmt(i18n.s.newVersionFoundSubTpl, {'tag': state.latestRelease!.tagName})
                          : i18n.s.checkUpdateIdleSub),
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
                            child: Text(
                              i18n.s.newVersionBadge,
                              style: const TextStyle(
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
                subtitle: Text(i18n.fmt(i18n.s.aboutSubtitleTpl, {'ver': kAppVersion})),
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
                        i18n.s.starBtn,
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
    );
  }

  String _blockedPlaceholderForScope(AppI18n i18n, BlockRuleScope scope) {
    return switch (scope) {
      BlockRuleScope.tag => i18n.s.blockedPlaceholderTag,
      BlockRuleScope.author => i18n.s.blockedPlaceholderAuthor,
      BlockRuleScope.title => i18n.s.blockedPlaceholderTitle,
      BlockRuleScope.all => i18n.s.blockedTagsPlaceholder,
    };
  }

  ({String label, Color bg, Color fg}) _scopeVisuals(
    BuildContext context,
    AppI18n i18n,
    BlockRuleScope scope,
  ) {
    final isDark = LiquidTokens.isDark(context);
    return switch (scope) {
      BlockRuleScope.all => (
        label: i18n.s.blockedScopeAll,
        bg: isDark ? const Color(0x22E4EFEB) : const Color(0x14202929),
        fg: LiquidTokens.muted(context),
      ),
      BlockRuleScope.tag => (
        label: i18n.s.blockedScopeTagShort,
        bg: LiquidTokens.accentSoft(context),
        fg: LiquidTokens.accentStrong(context),
      ),
      BlockRuleScope.author => (
        label: i18n.s.blockedScopeAuthorShort,
        bg: isDark ? const Color(0x2660A5FA) : const Color(0x182563EB),
        fg: isDark ? const Color(0xFF93C5FD) : const Color(0xFF1D4ED8),
      ),
      BlockRuleScope.title => (
        label: i18n.s.blockedScopeTitleShort,
        bg: isDark ? const Color(0x26F59E0B) : const Color(0x18D97706),
        fg: isDark ? const Color(0xFFFCD34D) : const Color(0xFFB45309),
      ),
    };
  }

  void _submitBlockRule(HybridController ctrl) {
    final formatted = formatScopedBlockRule(
      _blockTagCtrl.text,
      scope: _blockScope,
      exact: _blockExact,
    );
    if (formatted.isEmpty) return;
    ctrl.addBlockedTag(formatted);
    _blockTagCtrl.clear();
  }

  void _submitLocalFavTag(HybridController ctrl) {
    final clean = _localFavTagCtrl.text.trim();
    if (clean.isEmpty) return;
    ctrl.addLocalFavoriteTag(clean);
    _localFavTagCtrl.clear();
  }

  void _submitCommentBlockKeyword(HybridController ctrl) {
    final clean = _commentBlockCtrl.text.trim();
    if (clean.isEmpty) return;
    ctrl.addCommentBlockedKeyword(clean);
    _commentBlockCtrl.clear();
  }

  Future<void> _confirmClearCommentBlockedKeywords(
    BuildContext context,
    AppI18n i18n,
    HybridController ctrl,
    int count,
  ) async {
    final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.commentBlockClearConfirmTitle),
        content: Text(
          i18n.fmt(i18n.s.commentBlockClearConfirmMsgTpl, {'count': count}),
        ),
        actions: [
          CupertinoDialogAction(
            child: Text(i18n.s.cancel),
            onPressed: () => Navigator.pop(ctx, false),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            child: Text(i18n.s.blockedClearAll),
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (ok == true) {
      await ctrl.clearCommentBlockedKeywords();
    }
  }

  Future<void> _toggleAppLock(
    bool nextEnabled,
    HybridState state,
    AppI18n i18n,
    HybridController ctrl,
  ) async {
    if (_appLockBusy) return;
    setState(() => _appLockBusy = true);
    try {
      final available = await AppLockService.instance.isAvailable();
      if (nextEnabled) {
        if (!available) {
          if (mounted) _showNotice(i18n.s.appLockUnavailableMsg);
          return;
        }
        final ok = await AppLockService.instance.authenticate(
          localizedReason: i18n.s.appLockVerifyEnableReason,
        );
        if (!ok || !mounted) return;
        await ctrl.updateSettings(state.settings.copyWith(appLockEnabled: true));
      } else {
        if (available) {
          final ok = await AppLockService.instance.authenticate(
            localizedReason: i18n.s.appLockVerifyDisableReason,
          );
          if (!ok || !mounted) return;
        }
        await ctrl.updateSettings(state.settings.copyWith(appLockEnabled: false));
      }
    } finally {
      if (mounted) setState(() => _appLockBusy = false);
    }
  }

  Future<void> _confirmClearBlockedTags(
    BuildContext context,
    AppI18n i18n,
    HybridController ctrl,
    int count,
  ) async {
    final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(i18n.s.blockedClearConfirmTitle),
        content: Text(i18n.fmt(i18n.s.blockedClearConfirmMsgTpl, {'count': count})),
        actions: [
          CupertinoDialogAction(
            child: Text(i18n.s.cancel),
            onPressed: () => Navigator.pop(ctx, false),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            child: Text(i18n.s.blockedClearAll),
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (ok == true) {
      await ctrl.clearBlockedTags();
      if (mounted) setState(() => _blockFilterScope = null);
    }
  }

  Future<void> _showEditBlockRuleSheet(
    BuildContext context,
    AppI18n i18n,
    HybridController ctrl,
    String rawRule,
    ParsedBlockRule parsed,
  ) async {
    await showCupertinoModalPopup<void>(
      context: context,
      useRootNavigator: true,
      builder: (_) => _BlockRuleEditSheet(
        i18n: i18n,
        initialRaw: rawRule,
        parsed: parsed,
        onUpdateRule: (oldRule, newRule) => ctrl.updateBlockedTag(oldRule, newRule),
        onDeleteRule: (rule) => ctrl.removeBlockedTag(rule),
      ),
    );
  }

  Widget _buildInlineInputBar({
    required BuildContext context,
    required TextEditingController controller,
    required String placeholder,
    required IconData leadingIcon,
    required String buttonLabel,
    required VoidCallback onSubmit,
  }) {
    return Row(
      children: [
        Expanded(
          child: Container(
            height: 40,
            decoration: BoxDecoration(
              color: LiquidTokens.elevated(context),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: LiquidTokens.separator(context)),
            ),
            child: Row(
              children: [
                const SizedBox(width: 11),
                Icon(leadingIcon, size: 15, color: LiquidTokens.muted(context)),
                Expanded(
                  child: CupertinoTextField.borderless(
                    controller: controller,
                    placeholder: placeholder,
                    placeholderStyle: TextStyle(
                      fontSize: 12.5,
                      color: LiquidTokens.muted(context).withValues(alpha: 0.68),
                    ),
                    style: TextStyle(
                      fontSize: 13.5,
                      color: LiquidTokens.ink(context),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => onSubmit(),
                  ),
                ),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: controller,
                  builder: (ctx, val, _) {
                    if (val.text.isEmpty) return const SizedBox(width: 6);
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => controller.clear(),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
                        child: Icon(
                          CupertinoIcons.clear_circled_solid,
                          size: 16,
                          color: LiquidTokens.muted(ctx),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (ctx, val, _) {
            final hasText = val.text.trim().isNotEmpty;
            return LiquidSpringControl(
              onTap: hasText ? onSubmit : null,
              child: Container(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(
                  color: hasText ? LiquidTokens.scene(ctx) : LiquidTokens.elevated(ctx),
                  borderRadius: BorderRadius.circular(14),
                  border: hasText ? null : Border.all(color: LiquidTokens.separator(ctx)),
                ),
                alignment: Alignment.center,
                child: Text(
                  buttonLabel,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: hasText ? CupertinoColors.white : LiquidTokens.muted(ctx),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildEmptyTagBanner(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      decoration: BoxDecoration(
        color: LiquidTokens.elevated(context).withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: LiquidTokens.accentSoft(context),
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Icon(icon, size: 15, color: LiquidTokens.accentStrong(context)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: LiquidTokens.ink(context),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.35,
                    color: LiquidTokens.muted(context),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBlacklistRuleChip(
    BuildContext context,
    AppI18n i18n,
    HybridController ctrl,
    String rawRule,
    ParsedBlockRule? parsed,
  ) {
    final isDark = LiquidTokens.isDark(context);
    final scope = parsed?.scope ?? BlockRuleScope.all;
    final exact = parsed?.exact ?? false;
    final term = parsed?.term ?? rawRule;
    final vis = _scopeVisuals(context, i18n, scope);

    return GestureDetector(
      onTap: parsed == null ? null : () => _showEditBlockRuleSheet(context, i18n, ctrl, rawRule, parsed),
      child: Container(
        padding: const EdgeInsets.fromLTRB(7, 5, 6, 5),
        decoration: BoxDecoration(
          color: LiquidTokens.elevated(context),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: LiquidTokens.separator(context)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: vis.bg,
                borderRadius: BorderRadius.circular(7),
              ),
              child: Text(
                vis.label,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: vis.fg,
                ),
              ),
            ),
            if (exact) ...[
              const SizedBox(width: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0x28E56B6F) : const Color(0x16C53D43),
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Text(
                  '=${i18n.s.blockedExact}',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: isDark ? LiquidTokens.dangerDark : LiquidTokens.dangerLight,
                  ),
                ),
              ),
            ],
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                term,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: LiquidTokens.ink(context),
                ),
              ),
            ),
            const SizedBox(width: 3),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => ctrl.removeBlockedTag(rawRule),
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: Icon(CupertinoIcons.xmark, size: 11.5, color: LiquidTokens.muted(context)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBlacklistTab(
    BuildContext context,
    HybridState state,
    AppI18n i18n,
    HybridController ctrl,
  ) {
    final blockedRules = state.settings.blockedTags;
    final parsedEntries = [
      for (final raw in blockedRules) (raw: raw, parsed: parseBlockRule(raw)),
    ];
    final scopeCounts = <BlockRuleScope, int>{};
    for (final entry in parsedEntries) {
      final scope = entry.parsed?.scope ?? BlockRuleScope.all;
      scopeCounts[scope] = (scopeCounts[scope] ?? 0) + 1;
    }
    final activeFilter = (_blockFilterScope != null && (scopeCounts[_blockFilterScope] ?? 0) > 0)
        ? _blockFilterScope
        : null;
    final visibleEntries = activeFilter == null
        ? parsedEntries
        : parsedEntries.where((e) => (e.parsed?.scope ?? BlockRuleScope.all) == activeFilter).toList();
    final commentKeywords = state.settings.commentBlockedKeywords;
    final localTags = state.settings.localFavoriteTags;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 12, right: 8, bottom: 8),
          child: Row(
            children: [
              Text(
                i18n.s.sectionBlockedTags,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
              ),
              if (blockedRules.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  i18n.fmt(i18n.s.blockedRuleCountTpl, {'count': blockedRules.length}),
                  style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(context).withValues(alpha: 0.78)),
                ),
              ],
              const Spacer(),
              if (blockedRules.isNotEmpty)
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  minimumSize: const Size(24, 22),
                  onPressed: () => _confirmClearBlockedTags(context, i18n, ctrl, blockedRules.length),
                  child: Text(
                    i18n.s.blockedClearAll,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: LiquidTokens.isDark(context) ? LiquidTokens.dangerDark : LiquidTokens.dangerLight,
                    ),
                  ),
                ),
            ],
          ),
        ),
        LiquidSolidCard(
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildInlineInputBar(
                      context: context,
                      controller: _blockTagCtrl,
                      placeholder: _blockedPlaceholderForScope(i18n, _blockScope),
                      leadingIcon: CupertinoIcons.nosign,
                      buttonLabel: i18n.s.add,
                      onSubmit: () => _submitBlockRule(ctrl),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Text(
                          i18n.s.blockedComposerHint,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: LiquidTokens.muted(context),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            physics: const BouncingScrollPhysics(),
                            child: Row(
                              children: [
                                for (final opt in [
                                  (scope: BlockRuleScope.all, label: i18n.s.blockedScopeAll),
                                  (scope: BlockRuleScope.tag, label: i18n.s.blockedScopeTag),
                                  (scope: BlockRuleScope.author, label: i18n.s.blockedScopeAuthor),
                                  (scope: BlockRuleScope.title, label: i18n.s.blockedScopeTitle),
                                ]) ...[
                                  GestureDetector(
                                    onTap: () => setState(() => _blockScope = opt.scope),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: _blockScope == opt.scope
                                            ? LiquidTokens.accentSoft(context)
                                            : LiquidTokens.elevated(context),
                                        borderRadius: BorderRadius.circular(999),
                                        border: Border.all(
                                          color: _blockScope == opt.scope
                                              ? LiquidTokens.accent(context)
                                              : LiquidTokens.separator(context),
                                        ),
                                      ),
                                      child: Text(
                                        opt.label,
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: _blockScope == opt.scope
                                              ? LiquidTokens.accentStrong(context)
                                              : LiquidTokens.muted(context),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                Container(
                                  width: 0.8,
                                  height: 14,
                                  margin: const EdgeInsets.only(right: 6),
                                  color: LiquidTokens.separator(context),
                                ),
                                GestureDetector(
                                  onTap: () => setState(() => _blockExact = !_blockExact),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: _blockExact
                                          ? LiquidTokens.accentSoft(context)
                                          : LiquidTokens.elevated(context),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: _blockExact
                                            ? LiquidTokens.accent(context)
                                            : LiquidTokens.separator(context),
                                      ),
                                    ),
                                    child: Text(
                                      '=${i18n.s.blockedExact}',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: _blockExact
                                            ? LiquidTokens.accentStrong(context)
                                            : LiquidTokens.muted(context),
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
                  ],
                ),
              ),
              Container(height: 0.7, color: LiquidTokens.separator(context)),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (blockedRules.isEmpty)
                      _buildEmptyTagBanner(
                        context,
                        icon: CupertinoIcons.nosign,
                        title: i18n.s.blockedEmptyTitle,
                        subtitle: i18n.s.blockedEmptySub,
                      )
                    else ...[
                      if (scopeCounts.length > 1) ...[
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          child: Row(
                            children: [
                              for (final filterOpt in <({BlockRuleScope? scope, String label})>[
                                (scope: null, label: '${i18n.s.blockedScopeAll} (${blockedRules.length})'),
                                for (final s in BlockRuleScope.values)
                                  if ((scopeCounts[s] ?? 0) > 0)
                                    (
                                      scope: s,
                                      label: '${_scopeVisuals(context, i18n, s).label} (${scopeCounts[s]})',
                                    ),
                              ]) ...[
                                GestureDetector(
                                  onTap: () => setState(() => _blockFilterScope = filterOpt.scope),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                                    decoration: BoxDecoration(
                                      color: activeFilter == filterOpt.scope
                                          ? LiquidTokens.scene(context)
                                          : LiquidTokens.elevated(context),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      filterOpt.label,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: activeFilter == filterOpt.scope
                                            ? CupertinoColors.white
                                            : LiquidTokens.muted(context),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final entry in visibleEntries)
                            _buildBlacklistRuleChip(context, i18n, ctrl, entry.raw, entry.parsed),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              Container(height: 0.7, color: LiquidTokens.separator(context)),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            i18n.s.blockedEnrichLabel,
                            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            i18n.s.blockedEnrichDesc,
                            style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(context)),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    CupertinoSwitch(
                      value: state.settings.enrichBlockedTags,
                      onChanged: (v) => ctrl.updateSettings(state.settings.copyWith(enrichBlockedTags: v)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Text(
            i18n.s.blockedSyntaxHint,
            style: TextStyle(fontSize: 11.5, height: 1.45, color: LiquidTokens.muted(context)),
          ),
        ),
        const SizedBox(height: 22),
        Padding(
          padding: const EdgeInsets.only(left: 12, right: 8, bottom: 8),
          child: Row(
            children: [
              Text(
                i18n.s.sectionCommentBlock,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
              ),
              if (commentKeywords.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  '${commentKeywords.length}',
                  style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(context).withValues(alpha: 0.78)),
                ),
              ],
              const Spacer(),
              if (commentKeywords.isNotEmpty)
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  minimumSize: const Size(24, 22),
                  onPressed: () => _confirmClearCommentBlockedKeywords(
                    context,
                    i18n,
                    ctrl,
                    commentKeywords.length,
                  ),
                  child: Text(
                    i18n.s.blockedClearAll,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: LiquidTokens.isDark(context) ? LiquidTokens.dangerDark : LiquidTokens.dangerLight,
                    ),
                  ),
                ),
            ],
          ),
        ),
        LiquidSolidCard(
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
                child: _buildInlineInputBar(
                  context: context,
                  controller: _commentBlockCtrl,
                  placeholder: i18n.s.commentBlockPlaceholder,
                  leadingIcon: CupertinoIcons.chat_bubble_text,
                  buttonLabel: i18n.s.add,
                  onSubmit: () => _submitCommentBlockKeyword(ctrl),
                ),
              ),
              Container(height: 0.7, color: LiquidTokens.separator(context)),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                child: commentKeywords.isEmpty
                    ? _buildEmptyTagBanner(
                        context,
                        icon: CupertinoIcons.eye_slash,
                        title: i18n.s.commentBlockEmptyTitle,
                        subtitle: i18n.s.commentBlockEmptySub,
                      )
                    : Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final kw in commentKeywords)
                            Container(
                              padding: const EdgeInsets.fromLTRB(10, 5.5, 6, 5.5),
                              decoration: BoxDecoration(
                                color: LiquidTokens.elevated(context),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: LiquidTokens.separator(context)),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(CupertinoIcons.eye_slash, size: 12, color: LiquidTokens.muted(context)),
                                  const SizedBox(width: 5),
                                  Flexible(
                                    child: Text(
                                      formatCommentBlockRuleLabel(kw, maxChars: 28),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w500,
                                        color: LiquidTokens.ink(context),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => ctrl.removeCommentBlockedKeyword(kw),
                                    child: Padding(
                                      padding: const EdgeInsets.all(3),
                                      child: Icon(
                                        CupertinoIcons.xmark,
                                        size: 11.5,
                                        color: LiquidTokens.muted(context),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 22),
        Padding(
          padding: const EdgeInsets.only(left: 12, right: 8, bottom: 8),
          child: Row(
            children: [
              Text(
                i18n.s.sectionLocalFavoriteTags,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
              ),
              if (localTags.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  i18n.fmt(i18n.s.localFavCountTpl, {'count': localTags.length}),
                  style: TextStyle(fontSize: 11.5, color: LiquidTokens.muted(context).withValues(alpha: 0.78)),
                ),
              ],
            ],
          ),
        ),
        LiquidSolidCard(
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
                child: _buildInlineInputBar(
                  context: context,
                  controller: _localFavTagCtrl,
                  placeholder: i18n.s.localFavoriteTagsPlaceholder,
                  leadingIcon: CupertinoIcons.bookmark,
                  buttonLabel: i18n.s.add,
                  onSubmit: () => _submitLocalFavTag(ctrl),
                ),
              ),
              Container(height: 0.7, color: LiquidTokens.separator(context)),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                child: localTags.isEmpty
                    ? _buildEmptyTagBanner(
                        context,
                        icon: CupertinoIcons.bookmark,
                        title: i18n.s.localFavEmptyTitle,
                        subtitle: i18n.s.localFavEmptySub,
                      )
                    : Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final tag in localTags)
                            Container(
                              padding: const EdgeInsets.fromLTRB(10, 5.5, 6, 5.5),
                              decoration: BoxDecoration(
                                color: LiquidTokens.accentSoft(context),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: LiquidTokens.accent(context).withValues(alpha: 0.22),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '#',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: LiquidTokens.accentStrong(context).withValues(alpha: 0.65),
                                    ),
                                  ),
                                  const SizedBox(width: 2),
                                  Text(
                                    i18n.td(tag),
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: LiquidTokens.accentStrong(context),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => ctrl.removeLocalFavoriteTag(tag),
                                    child: Padding(
                                      padding: const EdgeInsets.all(3),
                                      child: Icon(
                                        CupertinoIcons.xmark,
                                        size: 11.5,
                                        color: LiquidTokens.accentStrong(context),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAppearanceTab(
    BuildContext context,
    HybridState state,
    AppI18n i18n,
    HybridController ctrl,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 12, bottom: 8),
          child: Text(
            i18n.s.sectionInterfaceSettings,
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
                    Text(i18n.s.languageTitle, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                    const SizedBox(height: 8),
                    LiquidSegmentedPill<AppLanguage>(
                      value: state.settings.language,
                      items: [
                        (value: AppLanguage.zhHans, label: i18n.s.langZhHans),
                        (value: AppLanguage.zhHant, label: i18n.s.langZhHant),
                        (value: AppLanguage.en, label: i18n.s.langEn),
                      ],
                      onChanged: (lang) => ctrl.updateSettings(state.settings.copyWith(language: lang)),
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
                    Text(i18n.s.remoteConvTitle, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                    const SizedBox(height: 2),
                    Text(
                      i18n.s.remoteConvSub,
                      style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                    ),
                    const SizedBox(height: 8),
                    LiquidSegmentedPill<RemoteConversionMode>(
                      value: state.settings.remoteConversionMode,
                      items: [
                        (value: RemoteConversionMode.auto, label: i18n.s.remoteConvAuto),
                        (value: RemoteConversionMode.always, label: i18n.s.remoteConvAlways),
                        (value: RemoteConversionMode.off, label: i18n.s.remoteConvOff),
                      ],
                      onChanged: (mode) =>
                          ctrl.updateSettings(state.settings.copyWith(remoteConversionMode: mode)),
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
                    Text(i18n.s.themeTitle, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                    const SizedBox(height: 8),
                    LiquidSegmentedPill<AppThemeMode>(
                      value: state.settings.themeMode,
                      items: [
                        (value: AppThemeMode.system, label: i18n.s.themeSystem),
                        (value: AppThemeMode.light, label: i18n.s.themeLight),
                        (value: AppThemeMode.dark, label: i18n.s.themeDark),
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
                    Text(i18n.s.coverPrivacyTitle, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                    const SizedBox(height: 2),
                    Text(
                      i18n.s.coverPrivacySub,
                      style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                    ),
                    const SizedBox(height: 8),
                    LiquidSegmentedPill<CoverPrivacyMode>(
                      value: state.settings.coverPrivacyMode,
                      items: [
                        (value: CoverPrivacyMode.show, label: i18n.s.coverShow),
                        (value: CoverPrivacyMode.blur, label: i18n.s.coverBlur),
                        (value: CoverPrivacyMode.hide, label: i18n.s.coverHide),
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
                    Text(i18n.s.gridColumnsTitle, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                    const SizedBox(height: 2),
                    Text(
                      i18n.s.gridColumnsSub,
                      style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                    ),
                    const SizedBox(height: 8),
                    LiquidSegmentedPill<int>(
                      value: state.settings.gridColumns,
                      items: [
                        (value: 0, label: i18n.s.gridColumnsAuto),
                        (value: 2, label: i18n.s.gridColumns2),
                        (value: 3, label: i18n.s.gridColumns3),
                        (value: 4, label: i18n.s.gridColumns4),
                      ],
                      onChanged: (cols) => ctrl.updateSettings(state.settings.copyWith(gridColumns: cols)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Padding(
          padding: const EdgeInsets.only(left: 12, bottom: 8),
          child: Text(
            i18n.s.sectionReaderDefaults,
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
                    Text(i18n.s.defaultReaderModeTitle, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                    const SizedBox(height: 8),
                    LiquidSegmentedPill<MobileReaderMode>(
                      value: state.settings.readerMode,
                      items: [
                        (value: MobileReaderMode.vertical, label: i18n.s.readerModeVertical),
                        (value: MobileReaderMode.singleLtr, label: i18n.s.readerModeLtr),
                        (value: MobileReaderMode.singleRtl, label: i18n.s.readerModeRtl),
                        (value: MobileReaderMode.doublePage, label: i18n.s.readerModeDouble),
                      ],
                      onChanged: (rm) => ctrl.updateSettings(state.settings.copyWith(readerMode: rm)),
                    ),
                  ],
                ),
              ),
              Container(height: 0.7, color: LiquidTokens.separator(context)),
              CupertinoListTile(
                title: Text(i18n.s.readerPreloadTitle),
                subtitle: Text(i18n.s.readerPreloadSettingsSub),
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
            ],
          ),
        ),
        const SizedBox(height: 20),
        Padding(
          padding: const EdgeInsets.only(left: 12, bottom: 8),
          child: Text(
            i18n.s.sectionAppLock,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
          ),
        ),
        LiquidSolidCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              CupertinoListTile(
                title: Text(i18n.s.appLockTitle),
                subtitle: Text(i18n.s.appLockSub),
                trailing: CupertinoSwitch(
                  activeTrackColor: LiquidTokens.accent(context),
                  value: state.settings.appLockEnabled,
                  onChanged: _appLockBusy
                      ? null
                      : (v) => _toggleAppLock(v, state, i18n, ctrl),
                ),
              ),
              if (state.settings.appLockEnabled) ...[
                Container(height: 0.7, color: LiquidTokens.separator(context)),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        i18n.s.appLockTimeoutLabel,
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(height: 8),
                      LiquidSegmentedPill<int>(
                        value: state.settings.appLockTimeoutSeconds,
                        items: [
                          (value: 0, label: i18n.s.appLockTimeoutImmediate),
                          (value: 30, label: i18n.s.appLockTimeout30s),
                          (value: 60, label: i18n.s.appLockTimeout1m),
                          (value: 300, label: i18n.s.appLockTimeout5m),
                        ],
                        onChanged: (sec) => ctrl.updateSettings(
                          state.settings.copyWith(appLockTimeoutSeconds: sec),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildLanTab(
    BuildContext context,
    HybridState state,
    AppI18n i18n,
    HybridController ctrl,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 12, bottom: 8),
          child: Text(
            i18n.s.sectionHybridMode,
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
                items: [
                  (value: ConnectionPreference.auto, label: i18n.s.prefAuto),
                  (value: ConnectionPreference.lanOnly, label: i18n.s.prefLanOnly),
                  (value: ConnectionPreference.directOnly, label: i18n.s.prefDirectOnly),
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
                              ? i18n.s.lanConnectedDesc
                              : (state.pinAuthRequired
                                  ? i18n.s.lanPinDesc
                                  : i18n.s.lanUnreachableDesc))
                          : (state.pinAuthRequired
                              ? i18n.s.directPinDesc
                              : i18n.s.directDesc),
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
                i18n.s.sectionLanAddress,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
              ),
              const Spacer(),
              if (state.activeMode == ActiveMode.lanServer && state.connectedServerUrl != null)
                Text(
                  state.lanLatencyMs != null
                      ? i18n.fmt(i18n.s.connectedLatencyTpl, {'ms': state.lanLatencyMs})
                      : i18n.s.connectedNoLatency,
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
                prefix: Text(i18n.s.addressLabel),
                controller: _urlCtrl,
                placeholder: 'http://192.168.1.10:8800',
              ),
              Container(height: 0.7, color: LiquidTokens.separator(context)),
              CupertinoTextFormFieldRow(
                prefix: Text(i18n.s.tokenLabel),
                controller: _tokenCtrl,
                placeholder: i18n.s.tokenPlaceholder,
              ),
              Container(height: 0.7, color: LiquidTokens.separator(context)),
              CupertinoListTile(
                title: Text(
                  state.probing ? i18n.s.probingConnection : i18n.s.saveAndProbe,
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
                  i18n.s.scanPairingQr,
                  style: TextStyle(
                    color: LiquidTokens.accentStrong(context),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(i18n.s.scanPairingQrSub),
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
                  i18n.s.pastePairingUri,
                  style: TextStyle(
                    color: LiquidTokens.accentStrong(context),
                    fontWeight: FontWeight.w500,
                  ),
                ),
                subtitle: Text(i18n.s.pastePairingUriSub),
                onTap: _importPairingUri,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildProxyTab(
    BuildContext context,
    HybridState state,
    AppI18n i18n,
    HybridController ctrl,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 12, bottom: 8),
          child: Text(
            i18n.s.sectionAppProxy,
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
                    title: Text(i18n.s.enableAppProxy),
                    subtitle: Text(
                      state.settings.proxyEnabled && parsedProxy != null
                          ? i18n.fmt(i18n.s.proxyOnSubTpl, {
                              'scheme': parsedProxy.scheme,
                              'host': parsedProxy.host,
                              'port': parsedProxy.port,
                            })
                          : proxyReady
                              ? i18n.s.proxyReadyOffSub
                              : i18n.s.proxyIncompleteSub,
                    ),
                    onTap: proxyReady
                        ? null
                        : () {
                            showCupertinoDialog(
                              context: context,
                              builder: (ctx) => CupertinoAlertDialog(
                                title: Text(i18n.s.incompleteConfigTitle),
                                content: Text(i18n.s.incompleteProxyMsg),
                                actions: [
                                  CupertinoDialogAction(
                                    child: Text(i18n.s.ok),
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
                    prefix: Text(i18n.s.proxyAddressLabel),
                    controller: _proxyUrlCtrl,
                    placeholder: 'http://127.0.0.1:7890',
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                  ),
                  Container(height: 0.7, color: LiquidTokens.separator(context)),
                  CupertinoTextFormFieldRow(
                    prefix: Text(i18n.s.usernameLabel),
                    controller: _proxyUserCtrl,
                    placeholder: i18n.s.optionalNoAuth,
                    autocorrect: false,
                  ),
                  Container(height: 0.7, color: LiquidTokens.separator(context)),
                  Row(
                    children: [
                      Expanded(
                        child: CupertinoTextFormFieldRow(
                          prefix: Text(i18n.s.passwordLabel),
                          controller: _proxyPassCtrl,
                          obscureText: _obscureProxyPass,
                          placeholder: i18n.s.optionalAutoEscape,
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
                      _testingProxy ? i18n.s.testingProxy : i18n.s.testProxyConn,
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
                                  title: Text(i18n.s.cannotTestTitle),
                                  content: Text(i18n.s.cannotTestProxyMsg),
                                  actions: [
                                    CupertinoDialogAction(
                                      child: Text(i18n.s.ok),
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
                                title: Text(res.reachable ? i18n.s.testPassTitle : i18n.s.testFailTitle),
                                content: Text(res.message),
                                actions: [
                                  CupertinoDialogAction(
                                    child: Text(i18n.s.ok),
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
                      i18n.s.saveProxyConfig,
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
                            title: Text(i18n.s.invalidProxyTitle),
                            content: Text(i18n.s.invalidProxyMsg),
                            actions: [
                              CupertinoDialogAction(
                                child: Text(i18n.s.ok),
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
                          title: Text(i18n.s.proxySavedTitle),
                          content: Text(
                            activeProxy != null
                                ? i18n.fmt(i18n.s.proxySavedOnMsgTpl, {
                                    'scheme': activeProxy.scheme,
                                    'host': activeProxy.host,
                                    'port': activeProxy.port,
                                  })
                                : i18n.s.proxySavedOffMsg,
                          ),
                          actions: [
                            CupertinoDialogAction(
                              child: Text(i18n.s.ok),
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
            i18n.s.proxyFooterNote,
            style: TextStyle(fontSize: 11.5, height: 1.45, color: LiquidTokens.muted(context)),
          ),
        ),
        const SizedBox(height: 22),
        Padding(
          padding: const EdgeInsets.only(left: 12, bottom: 8),
          child: Text(
            i18n.s.sectionDirectDomains,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
          ),
        ),
        LiquidSolidCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              CupertinoListTile(
                title: Text(i18n.s.directApiDomainsLabel),
                subtitle: Text(
                  (_domainSnapshot != null && _domainSnapshot!.api.isNotEmpty)
                      ? _domainSnapshot!.api.first
                      : DirectJmSource.defaultApiDomains.first,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Container(height: 0.7, color: LiquidTokens.separator(context)),
              CupertinoListTile(
                title: Text(i18n.s.directImageDomainsLabel),
                subtitle: Text(
                  (_domainSnapshot != null && _domainSnapshot!.image.isNotEmpty)
                      ? _domainSnapshot!.image.first
                      : DirectJmSource.defaultImageDomains.first,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Container(height: 0.7, color: LiquidTokens.separator(context)),
              CupertinoListTile(
                title: Text(
                  _probingDomains ? i18n.s.probingDirectDomainsBtn : i18n.s.probeDirectDomainsBtn,
                  style: TextStyle(
                    color: LiquidTokens.accentStrong(context),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                trailing: _probingDomains ? const CupertinoActivityIndicator() : null,
                onTap: _probingDomains
                    ? null
                    : () async {
                        setState(() => _probingDomains = true);
                        try {
                          final direct = ctrl.directSource;
                          final res = await direct.probeDomains();
                          final snap = await direct.getDomainSnapshot();
                          final status = await direct.getDomainStatus();
                          if (mounted) {
                            setState(() {
                              _domainProbe = res;
                              _domainSnapshot = snap;
                              _hasCustomDomainState = status.pinnedApi.isNotEmpty ||
                                  status.pinnedImage.isNotEmpty ||
                                  status.demotedApi.isNotEmpty ||
                                  status.demotedImage.isNotEmpty;
                            });
                          }
                        } finally {
                          if (mounted) setState(() => _probingDomains = false);
                        }
                      },
              ),
              Container(height: 0.7, color: LiquidTokens.separator(context)),
              CupertinoListTile(
                title: Text(
                  i18n.s.refreshOfficialDomainsBtn,
                  style: TextStyle(color: LiquidTokens.accentStrong(context)),
                ),
                onTap: _probingDomains
                    ? null
                    : () async {
                        setState(() => _probingDomains = true);
                        try {
                          final direct = ctrl.directSource;
                          final res = await direct.refreshOfficialDomains();
                          final snap = await direct.getDomainSnapshot();
                          final status = await direct.getDomainStatus();
                          final custom = await direct.getCustomDomains();
                          if (mounted) {
                            setState(() {
                              _domainProbe = res;
                              _domainSnapshot = snap;
                              _customDomains = custom;
                              _hasCustomDomainState = status.pinnedApi.isNotEmpty ||
                                  status.pinnedImage.isNotEmpty ||
                                  status.demotedApi.isNotEmpty ||
                                  status.demotedImage.isNotEmpty ||
                                  custom.api.isNotEmpty ||
                                  custom.image.isNotEmpty;
                            });
                          }
                        } finally {
                          if (mounted) setState(() => _probingDomains = false);
                        }
                      },
              ),
              Container(height: 0.7, color: LiquidTokens.separator(context)),
              CupertinoListTile(
                title: Text(
                  i18n.s.addCustomDomainBtn,
                  style: TextStyle(color: LiquidTokens.accentStrong(context)),
                ),
                trailing: Icon(CupertinoIcons.add_circled, size: 18, color: LiquidTokens.accentStrong(context)),
                onTap: _probingDomains ? null : _promptAddCustomDomain,
              ),
              if (_customDomains.api.isNotEmpty || _customDomains.image.isNotEmpty) ...[
                Container(height: 0.7, color: LiquidTokens.separator(context)),
                for (final entry in [
                  ..._customDomains.api.map((h) => (kind: 'api', host: h)),
                  ..._customDomains.image.map((h) => (kind: 'image', host: h)),
                ])
                  CupertinoListTile(
                    title: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          margin: const EdgeInsets.only(right: 6),
                          decoration: BoxDecoration(
                            color: LiquidTokens.accentSoft(context),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '${entry.kind == 'api' ? 'API' : 'CDN'} · ${i18n.s.customDomainTag}',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: LiquidTokens.accentStrong(context),
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            entry.host,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                    trailing: CupertinoButton(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(28, 28),
                      onPressed: () async {
                        await ctrl.directSource.removeCustomDomain(
                          kind: entry.kind,
                          host: entry.host,
                        );
                        await _refreshDirectDomains();
                        if (!mounted) return;
                        _showNotice(i18n.s.customDomainRemoved);
                      },
                      child: const Icon(
                        CupertinoIcons.trash,
                        size: 16,
                        color: CupertinoColors.destructiveRed,
                      ),
                    ),
                  ),
              ],
              Container(height: 0.7, color: LiquidTokens.separator(context)),
              CupertinoListTile(
                title: Text(
                  i18n.s.resetDirectDomainsBtn,
                  style: TextStyle(
                    color: _hasCustomDomainState
                        ? LiquidTokens.accentStrong(context)
                        : LiquidTokens.muted(context),
                  ),
                ),
                onTap: _probingDomains
                    ? null
                    : () async {
                        setState(() => _probingDomains = true);
                        try {
                          final direct = ctrl.directSource;
                          await direct.resetPinnedDomains();
                          final res = await direct.probeDomains();
                          final snap = await direct.getDomainSnapshot();
                          final status = await direct.getDomainStatus();
                          if (mounted) {
                            setState(() {
                              _domainSnapshot = snap;
                              _domainProbe = res;
                              _hasCustomDomainState = status.pinnedApi.isNotEmpty ||
                                  status.pinnedImage.isNotEmpty ||
                                  status.demotedApi.isNotEmpty ||
                                  status.demotedImage.isNotEmpty;
                            });
                          }
                        } finally {
                          if (mounted) setState(() => _probingDomains = false);
                        }
                      },
              ),
              if (_domainProbe != null) ...[
                Container(height: 0.7, color: LiquidTokens.separator(context)),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final group in [
                        (
                          kind: 'api',
                          title: i18n.s.directApiDomainsLabel,
                          current: _domainSnapshot?.api ?? const <String>[],
                          rows: _domainProbe!.api,
                        ),
                        (
                          kind: 'image',
                          title: i18n.s.directImageDomainsLabel,
                          current: _domainSnapshot?.image ?? const <String>[],
                          rows: _domainProbe!.image,
                        ),
                      ]) ...[
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              group.title,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: LiquidTokens.muted(context),
                              ),
                            ),
                            if (group.rows.any((r) => r.reachable))
                              CupertinoButton(
                                padding: EdgeInsets.zero,
                                minimumSize: const Size(24, 24),
                                onPressed: () async {
                                  final order = group.rows
                                      .where((r) => r.reachable)
                                      .map((r) => r.domain)
                                      .toList();
                                  final snap = await ctrl.directSource.pinDomains(
                                    kind: group.kind,
                                    order: order,
                                  );
                                  final status = await ctrl.directSource.getDomainStatus();
                                  if (mounted) {
                                    setState(() {
                                      _domainSnapshot = snap;
                                      _hasCustomDomainState = status.pinnedApi.isNotEmpty ||
                                          status.pinnedImage.isNotEmpty ||
                                          status.demotedApi.isNotEmpty ||
                                          status.demotedImage.isNotEmpty;
                                    });
                                  }
                                },
                                child: Text(
                                  i18n.s.pinFastestNodes,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: LiquidTokens.accentStrong(context),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        for (final r in group.rows)
                          Container(
                            margin: const EdgeInsets.only(bottom: 6),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                            decoration: BoxDecoration(
                              color: LiquidTokens.elevated(context),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          r.domain,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 12.5),
                                        ),
                                      ),
                                      if (group.current.isNotEmpty && group.current.first == r.domain) ...[
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: LiquidTokens.accentStrong(context).withValues(alpha: 0.14),
                                            borderRadius: BorderRadius.circular(999),
                                          ),
                                          child: Text(
                                            i18n.s.primaryNodeBadge,
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w600,
                                              color: LiquidTokens.accentStrong(context),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  r.reachable && r.latencyMs != null
                                      ? '${r.latencyMs}ms'
                                      : i18n.s.nodeUnreachable,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: r.reachable
                                        ? const Color(0xFF2A7B62)
                                        : CupertinoColors.systemRed,
                                  ),
                                ),
                                if (r.reachable &&
                                    (group.current.isEmpty || group.current.first != r.domain)) ...[
                                  const SizedBox(width: 8),
                                  CupertinoButton(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    minimumSize: const Size(24, 24),
                                    color: LiquidTokens.solid(context),
                                    borderRadius: BorderRadius.circular(999),
                                    onPressed: () async {
                                      final snap = await ctrl.directSource.pinDomains(
                                        kind: group.kind,
                                        domain: r.domain,
                                      );
                                      final status = await ctrl.directSource.getDomainStatus();
                                      if (mounted) {
                                        setState(() {
                                          _domainSnapshot = snap;
                                          _hasCustomDomainState = status.pinnedApi.isNotEmpty ||
                                              status.pinnedImage.isNotEmpty ||
                                              status.demotedApi.isNotEmpty ||
                                              status.demotedImage.isNotEmpty;
                                        });
                                      }
                                    },
                                    child: Text(
                                      i18n.s.pinNode,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: LiquidTokens.accentStrong(context),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        const SizedBox(height: 8),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Text(
            i18n.s.directDomainsNote,
            style: TextStyle(fontSize: 11.5, height: 1.45, color: LiquidTokens.muted(context)),
          ),
        ),
        const SizedBox(height: 22),
        Padding(
          padding: const EdgeInsets.only(left: 12, bottom: 8),
          child: Text(
            i18n.s.mediaCacheSectionTitle,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: LiquidTokens.muted(context)),
          ),
        ),
        LiquidSolidCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              CupertinoListTile(
                title: Text(
                  _mediaCacheStats == null || _mediaCacheStats!.totalFiles == 0
                      ? i18n.s.mediaCacheEmpty
                      : i18n.fmt(i18n.s.mediaCacheStatsTpl, {
                          'covers': _mediaCacheStats!.coverFiles,
                          'pages': _mediaCacheStats!.pageFiles,
                          'mb': (_mediaCacheStats!.totalBytes / (1024 * 1024)).toStringAsFixed(1),
                        }),
                  style: const TextStyle(fontSize: 13.5),
                ),
              ),
              Container(height: 0.7, color: LiquidTokens.separator(context)),
              CupertinoListTile(
                title: Text(
                  i18n.s.clearMediaCacheBtn,
                  style: const TextStyle(
                    color: CupertinoColors.destructiveRed,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                trailing: _clearingCache ? const CupertinoActivityIndicator() : null,
                onTap: _clearingCache
                    ? null
                    : () async {
                        setState(() => _clearingCache = true);
                        try {
                          await MediaDiskCache.instance.clearAll();
                          await SwrSnapshotStore.instance.clearAll();
                          PaintingBinding.instance.imageCache.clear();
                          final stats = await MediaDiskCache.instance.getStats();
                          if (mounted) {
                            setState(() => _mediaCacheStats = stats);
                            _showNotice(i18n.s.clearMediaCacheDone);
                          }
                        } finally {
                          if (mounted) setState(() => _clearingCache = false);
                        }
                      },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _DailyCalendarSheet extends ConsumerStatefulWidget {
  final Future<DailyCheckinInfo> Function() loadDaily;
  final Future<CheckinResult> Function() onCheckin;

  const _DailyCalendarSheet({required this.loadDaily, required this.onCheckin});

  @override
  ConsumerState<_DailyCalendarSheet> createState() => _DailyCalendarSheetState();
}

class _DailyCalendarSheetState extends ConsumerState<_DailyCalendarSheet> {
  DailyCheckinInfo? _info;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  bool _authExpired = false;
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
      _authExpired = false;
    });
    try {
      final info = await widget.loadDaily();
      if (mounted) setState(() => _info = info);
    } catch (e) {
      if (mounted) {
        final expired = isSessionExpiredError(e);
        final i18n = ref.read(appI18nProvider);
        setState(() {
          _authExpired = expired;
          _error = expired ? i18n.s.sessionExpiredMessage : '$e'.replaceFirst('Exception: ', '');
        });
      }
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
        final expired = isSessionExpiredError(e);
        final i18n = ref.read(appI18nProvider);
        if (expired) {
          setState(() {
            _authExpired = true;
            _error = i18n.s.sessionExpiredMessage;
          });
        } else {
          setState(() => _toast = '$e'.replaceFirst('Exception: ', ''));
        }
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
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
                  Expanded(
                    child: Text(
                      info != null && info.eventName.isNotEmpty
                          ? i18n.td(info.eventName)
                          : i18n.s.dailyCalendarFallback,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                    ),
                  ),
                  CupertinoButton(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(32, 32),
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(i18n.s.done),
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
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _authExpired ? _error! : i18n.fmt(i18n.s.loadFailedTpl, {'msg': _error}),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: CupertinoColors.systemRed),
                      ),
                      if (_authExpired) ...[
                        const SizedBox(height: 12),
                        CupertinoButton.filled(
                          onPressed: () async {
                            final ok = await showAccountLoginSheet(context, ref);
                            if (ok && mounted) {
                              await _fetch();
                            }
                          },
                          child: Text(i18n.s.reloginNow),
                        ),
                      ],
                    ],
                  ),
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
                            i18n.fmt(i18n.s.dailyStreakTpl, {'days': info.streakDays}),
                            style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                          ),
                          if (info.progressText.isNotEmpty)
                            Text(
                              i18n.fmt(i18n.s.dailyProgressTpl, {'progress': info.progressText}),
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
                              i18n.fmt(i18n.s.daily3DaysTpl, {
                                'coin': info.threeDaysCoin,
                                'exp': info.threeDaysExp,
                              }),
                            if (info.sevenDaysCoin.isNotEmpty)
                              i18n.fmt(i18n.s.daily7DaysTpl, {
                                'coin': info.sevenDaysCoin,
                                'exp': info.sevenDaysExp,
                              }),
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
                              d.label.isNotEmpty ? i18n.td(d.label) : '${d.day}',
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
                                i18n.s.dailyBonusChar,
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
                    i18n.td(_toast!),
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
                          ? i18n.s.dailyCheckedToday
                          : (_busy ? i18n.s.checkingIn : i18n.s.dailyCheckinNow),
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

class _BlockRuleEditSheet extends StatefulWidget {
  final AppI18n i18n;
  final String initialRaw;
  final ParsedBlockRule parsed;
  final Future<void> Function(String oldRule, String newRule) onUpdateRule;
  final Future<void> Function(String rule) onDeleteRule;

  const _BlockRuleEditSheet({
    required this.i18n,
    required this.initialRaw,
    required this.parsed,
    required this.onUpdateRule,
    required this.onDeleteRule,
  });

  @override
  State<_BlockRuleEditSheet> createState() => _BlockRuleEditSheetState();
}

class _BlockRuleEditSheetState extends State<_BlockRuleEditSheet> {
  late String _currentRaw;
  late BlockRuleScope _scope;
  late bool _exact;

  @override
  void initState() {
    super.initState();
    _currentRaw = widget.initialRaw;
    _scope = widget.parsed.scope;
    _exact = widget.parsed.exact;
  }

  Future<void> _applyChange({BlockRuleScope? scope, bool? exact}) async {
    final nextScope = scope ?? _scope;
    final nextExact = exact ?? _exact;
    final nextRaw = formatScopedBlockRule(
      widget.parsed.term,
      scope: nextScope,
      exact: nextExact,
    );
    if (nextRaw.isEmpty) return;
    final prevRaw = _currentRaw;
    setState(() {
      _scope = nextScope;
      _exact = nextExact;
      _currentRaw = nextRaw;
    });
    await widget.onUpdateRule(prevRaw, nextRaw);
  }

  @override
  Widget build(BuildContext context) {
    final i18n = widget.i18n;
    final isDark = LiquidTokens.isDark(context);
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
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          i18n.fmt(i18n.s.blockedEditRuleTitleTpl, {'term': widget.parsed.term}),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          i18n.s.blockedEditRuleDesc,
                          style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                        ),
                      ],
                    ),
                  ),
                  CupertinoButton(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(32, 32),
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(i18n.s.done),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              LiquidSolidCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                      child: LiquidSegmentedPill<BlockRuleScope>(
                        value: _scope,
                        items: [
                          (value: BlockRuleScope.all, label: i18n.s.blockedScopeAll),
                          (value: BlockRuleScope.tag, label: i18n.s.blockedScopeTag),
                          (value: BlockRuleScope.author, label: i18n.s.blockedScopeAuthor),
                          (value: BlockRuleScope.title, label: i18n.s.blockedScopeTitle),
                        ],
                        onChanged: (next) => _applyChange(scope: next),
                      ),
                    ),
                    Container(height: 0.7, color: LiquidTokens.separator(context)),
                    CupertinoListTile(
                      title: Text(i18n.s.blockedMatchExactLabel, style: const TextStyle(fontSize: 14.5)),
                      subtitle: Text(
                        formatScopedBlockRule(widget.parsed.term, scope: _scope, exact: _exact),
                        style: TextStyle(fontSize: 12, color: LiquidTokens.muted(context)),
                      ),
                      trailing: CupertinoSwitch(
                        value: _exact,
                        onChanged: (v) => _applyChange(exact: v),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              LiquidSpringControl(
                onTap: () async {
                  final navigator = Navigator.of(context);
                  await widget.onDeleteRule(_currentRaw);
                  if (mounted) navigator.pop();
                },
                child: Container(
                  height: 44,
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0x28E56B6F) : const Color(0x14C53D43),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    i18n.s.blockedDeleteRule,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: isDark ? LiquidTokens.dangerDark : LiquidTokens.dangerLight,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
