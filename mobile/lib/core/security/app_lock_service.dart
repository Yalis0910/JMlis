import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:local_auth/local_auth.dart';

import '../platform/platform_capabilities.dart';

abstract class AppLockBackend {
  Future<bool> isDeviceSupported();
  Future<bool> canCheckBiometrics();
  Future<bool> authenticate({required String localizedReason});
}

class LocalAuthAppLockBackend implements AppLockBackend {
  final LocalAuthentication _auth = LocalAuthentication();

  @override
  Future<bool> isDeviceSupported() async {
    if (!supportsBiometricLock) return false;
    try {
      return await _auth.isDeviceSupported();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> canCheckBiometrics() async {
    if (!supportsBiometricLock) return false;
    try {
      return await _auth.canCheckBiometrics;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> authenticate({required String localizedReason}) async {
    if (!supportsBiometricLock) return false;
    try {
      return await _auth.authenticate(
        localizedReason: localizedReason,
        options: const AuthenticationOptions(
          biometricOnly: false,
          stickyAuth: true,
          useErrorDialogs: true,
        ),
      );
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }
}

class AppLockService {
  static AppLockService instance = AppLockService();

  final AppLockBackend _backend;
  int _activeAuthDepth = 0;

  bool get isAuthenticating => _activeAuthDepth > 0;

  AppLockService({AppLockBackend? backend})
      : _backend = backend ?? LocalAuthAppLockBackend();

  Future<bool> isAvailable() async {
    final supported = await _backend.isDeviceSupported();
    if (supported) return true;
    return await _backend.canCheckBiometrics();
  }

  Future<bool> authenticate({required String localizedReason}) async {
    _activeAuthDepth++;
    try {
      return await _backend.authenticate(localizedReason: localizedReason);
    } finally {
      if (_activeAuthDepth > 0) {
        _activeAuthDepth--;
      }
    }
  }
}

/// Pure, unit-testable state machine controlling biometric lock, privacy cover,
/// background timeout, and prompt debounce without re-lock loops.
class AppLockStateMachine {
  bool enabled;
  int timeoutSeconds;
  bool locked;
  bool privacyCoverVisible;
  bool authenticating = false;
  DateTime? backgroundedAt;
  DateTime? lastAuthDismissedAt;

  final DateTime Function() _now;
  final bool Function()? _isExternalAuthActive;

  bool get isAuthInProgress =>
      authenticating || (_isExternalAuthActive?.call() ?? false);

  AppLockStateMachine({
    required this.enabled,
    required this.timeoutSeconds,
    bool? initiallyLocked,
    DateTime Function()? now,
    bool Function()? isExternalAuthActive,
  })  : locked = enabled && (initiallyLocked ?? enabled),
        privacyCoverVisible = enabled && (initiallyLocked ?? enabled),
        _now = now ?? DateTime.now,
        _isExternalAuthActive = isExternalAuthActive;

  void updateConfig({
    required bool enabled,
    required int timeoutSeconds,
  }) {
    this.enabled = enabled;
    this.timeoutSeconds = timeoutSeconds.clamp(0, 3600);
    if (!enabled) {
      locked = false;
      privacyCoverVisible = false;
      backgroundedAt = null;
      lastAuthDismissedAt = null;
    }
  }

  /// Processes an [AppLifecycleState] transition.
  /// Returns `true` when the caller should auto-trigger the auth prompt.
  bool onLifecycleChanged(AppLifecycleState state) {
    if (!enabled) {
      privacyCoverVisible = false;
      backgroundedAt = null;
      return false;
    }

    switch (state) {
      case AppLifecycleState.inactive:
        if (!isAuthInProgress) {
          privacyCoverVisible = true;
        }
        return false;

      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        if (!isAuthInProgress) {
          privacyCoverVisible = true;
          backgroundedAt ??= _now();
          if (timeoutSeconds <= 0) {
            locked = true;
          }
        }
        return false;

      case AppLifecycleState.detached:
        return false;

      case AppLifecycleState.resumed:
        // Critical: Android emits inactive/resumed around BiometricPrompt.
        if (isAuthInProgress) {
          return false;
        }
        privacyCoverVisible = false;
        final bg = backgroundedAt;
        backgroundedAt = null;
        if (bg != null) {
          final elapsedSeconds = _now().difference(bg).inSeconds;
          if (elapsedSeconds >= timeoutSeconds) {
            locked = true;
          }
        }
        if (locked) {
          final dismissed = lastAuthDismissedAt;
          if (dismissed == null ||
              _now().difference(dismissed).inMilliseconds >= 800) {
            return true;
          }
        }
        return false;
    }
  }

  void onAuthStarted() {
    authenticating = true;
  }

  void onAuthFinished({
    required bool succeeded,
    bool hardwareUnavailable = false,
  }) {
    authenticating = false;
    backgroundedAt = null;
    if (succeeded || hardwareUnavailable) {
      locked = false;
      privacyCoverVisible = false;
      lastAuthDismissedAt = null;
    } else {
      lastAuthDismissedAt = _now();
    }
  }
}
