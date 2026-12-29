import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_i18n.dart';
import '../../core/security/app_lock_service.dart';
import '../../data/repositories/hybrid_controller.dart';
import '../theme/liquid_glass_theme.dart';
import 'liquid_glass.dart';

/// Full-app biometric / device-credential lock overlay placed in `CupertinoApp.builder`
/// so every route (tabs, reader, detail sheets) is covered on cold start & background resume.
class AppLockGate extends ConsumerStatefulWidget {
  final bool initialEnabled;
  final int initialTimeoutSeconds;
  final Widget child;

  const AppLockGate({
    super.key,
    required this.initialEnabled,
    required this.initialTimeoutSeconds,
    required this.child,
  });

  @override
  ConsumerState<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends ConsumerState<AppLockGate>
    with WidgetsBindingObserver {
  late final AppLockStateMachine _machine;

  @override
  void initState() {
    super.initState();
    _machine = AppLockStateMachine(
      enabled: widget.initialEnabled,
      timeoutSeconds: widget.initialTimeoutSeconds,
      initiallyLocked: widget.initialEnabled,
      isExternalAuthActive: () => AppLockService.instance.isAuthenticating,
    );
    WidgetsBinding.instance.addObserver(this);
    if (_machine.locked) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _attemptUnlock());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final shouldPrompt = _machine.onLifecycleChanged(state);
    if (mounted) {
      setState(() {});
    }
    if (shouldPrompt) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _attemptUnlock());
    }
  }

  Future<void> _attemptUnlock() async {
    if (!mounted || _machine.authenticating || !_machine.locked) return;
    _machine.onAuthStarted();
    setState(() {});

    final i18n = ref.read(appI18nProvider);
    final available = await AppLockService.instance.isAvailable();
    if (!available) {
      _machine.onAuthFinished(succeeded: true, hardwareUnavailable: true);
      final ctrl = ref.read(hybridControllerProvider.notifier);
      final cur = ctrl.currentState.settings;
      if (cur.appLockEnabled) {
        await ctrl.updateSettings(cur.copyWith(appLockEnabled: false));
      }
      if (mounted) setState(() {});
      return;
    }

    final ok = await AppLockService.instance.authenticate(
      localizedReason: i18n.s.appLockPromptReason,
    );
    _machine.onAuthFinished(succeeded: ok);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<({bool enabled, int timeout})>(
      hybridControllerProvider.select(
        (s) => (
          enabled: s.settings.appLockEnabled,
          timeout: s.settings.appLockTimeoutSeconds,
        ),
      ),
      (_, next) {
        final prevLocked = _machine.locked;
        final prevCover = _machine.privacyCoverVisible;
        _machine.updateConfig(
          enabled: next.enabled,
          timeoutSeconds: next.timeout,
        );
        if (mounted &&
            (prevLocked != _machine.locked ||
                prevCover != _machine.privacyCoverVisible)) {
          setState(() {});
        }
      },
    );

    final showOverlay = _machine.locked || _machine.privacyCoverVisible;
    return Stack(
      children: [
        widget.child,
        if (showOverlay)
          Positioned.fill(
            child: _machine.locked
                ? _buildLockScreen(context)
                : _buildPrivacyShield(context),
          ),
      ],
    );
  }

  Widget _buildPrivacyShield(BuildContext context) {
    final isDark = LiquidTokens.isDark(context);
    return AbsorbPointer(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
        child: ColoredBox(
          color: (isDark ? LiquidTokens.darkCanvas : LiquidTokens.lightPaper)
              .withValues(alpha: 0.96),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: Image.asset(
                    'assets/icon/app_icon_ui.png',
                    width: 68,
                    height: 68,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'JMlis',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: LiquidTokens.ink(context),
                    decoration: TextDecoration.none,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLockScreen(BuildContext context) {
    final i18n = ref.watch(appI18nProvider);
    final isDark = LiquidTokens.isDark(context);
    return ColoredBox(
      color: isDark ? LiquidTokens.darkCanvas : LiquidTokens.lightPaper,
      child: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: LiquidGlassSurface(
              variant: LiquidGlassVariant.tinted,
              borderRadius: 28,
              padding: const EdgeInsets.fromLTRB(26, 30, 26, 26),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: Image.asset(
                      'assets/icon/app_icon_ui.png',
                      width: 68,
                      height: 68,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    i18n.s.appLockScreenTitle,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: LiquidTokens.ink(context),
                      decoration: TextDecoration.none,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    i18n.s.appLockScreenSubtitle,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.45,
                      color: LiquidTokens.muted(context),
                      decoration: TextDecoration.none,
                    ),
                  ),
                  const SizedBox(height: 24),
                  LiquidSpringControl(
                    onTap: _machine.authenticating ? null : _attemptUnlock,
                    child: Container(
                      width: double.infinity,
                      height: 48,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: LiquidTokens.scene(context),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: _machine.authenticating
                          ? const CupertinoActivityIndicator(
                              color: CupertinoColors.white,
                            )
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  CupertinoIcons.lock_open_fill,
                                  size: 17,
                                  color: CupertinoColors.white,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  i18n.s.appLockUnlockBtn,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: CupertinoColors.white,
                                    decoration: TextDecoration.none,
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
        ),
      ),
    );
  }
}
