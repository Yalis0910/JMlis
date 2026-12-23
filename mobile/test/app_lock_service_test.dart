import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/security/app_lock_service.dart';

class _FakeAppLockBackend implements AppLockBackend {
  bool deviceSupported;
  bool biometrics;
  bool authResult;
  bool throwOnAuth;
  Completer<bool>? pendingAuth;
  int authCalls = 0;

  _FakeAppLockBackend({
    this.deviceSupported = true,
    this.biometrics = true,
    this.authResult = true,
    this.throwOnAuth = false,
  });

  @override
  Future<bool> isDeviceSupported() async => deviceSupported;

  @override
  Future<bool> canCheckBiometrics() async => biometrics;

  @override
  Future<bool> authenticate({required String localizedReason}) async {
    authCalls++;
    if (throwOnAuth) {
      throw StateError('auth boom');
    }
    if (pendingAuth != null) {
      return pendingAuth!.future;
    }
    return authResult;
  }
}

void main() {
  group('AppLockStateMachine', () {
    test('cold start starts locked and covered when enabled', () {
      final sm = AppLockStateMachine(
        enabled: true,
        timeoutSeconds: 60,
        initiallyLocked: true,
      );
      expect(sm.locked, isTrue);
      expect(sm.privacyCoverVisible, isTrue);
      expect(sm.authenticating, isFalse);
    });

    test('disabled state machine never locks or shows cover', () {
      final sm = AppLockStateMachine(
        enabled: false,
        timeoutSeconds: 0,
        initiallyLocked: true,
      );
      expect(sm.locked, isFalse);
      expect(sm.privacyCoverVisible, isFalse);
      expect(sm.onLifecycleChanged(AppLifecycleState.paused), isFalse);
      expect(sm.onLifecycleChanged(AppLifecycleState.resumed), isFalse);
      expect(sm.locked, isFalse);
    });

    test('paused + resumed before timeout does not lock', () {
      var now = DateTime(2026, 12, 23, 14, 0, 0);
      final sm = AppLockStateMachine(
        enabled: true,
        timeoutSeconds: 60,
        initiallyLocked: false,
        now: () => now,
      );

      expect(sm.onLifecycleChanged(AppLifecycleState.paused), isFalse);
      expect(sm.privacyCoverVisible, isTrue);
      expect(sm.locked, isFalse);

      now = now.add(const Duration(seconds: 30));
      expect(sm.onLifecycleChanged(AppLifecycleState.resumed), isFalse);
      expect(sm.privacyCoverVisible, isFalse);
      expect(sm.locked, isFalse);
    });

    test('paused + resumed after timeout locks and triggers auth prompt', () {
      var now = DateTime(2026, 12, 23, 14, 0, 0);
      final sm = AppLockStateMachine(
        enabled: true,
        timeoutSeconds: 60,
        initiallyLocked: false,
        now: () => now,
      );

      sm.onLifecycleChanged(AppLifecycleState.paused);
      now = now.add(const Duration(seconds: 65));

      final shouldPrompt = sm.onLifecycleChanged(AppLifecycleState.resumed);
      expect(shouldPrompt, isTrue);
      expect(sm.locked, isTrue);
      expect(sm.privacyCoverVisible, isFalse);
    });

    test('timeoutSeconds == 0 locks immediately on paused', () {
      final sm = AppLockStateMachine(
        enabled: true,
        timeoutSeconds: 0,
        initiallyLocked: false,
      );

      sm.onLifecycleChanged(AppLifecycleState.paused);
      expect(sm.locked, isTrue);
      expect(sm.privacyCoverVisible, isTrue);
    });

    test('lifecycle churn while authenticating does not re-lock or loop prompt', () {
      var now = DateTime(2026, 12, 23, 14, 0, 0);
      final sm = AppLockStateMachine(
        enabled: true,
        timeoutSeconds: 0,
        initiallyLocked: true,
        now: () => now,
      );

      sm.onAuthStarted();
      expect(sm.onLifecycleChanged(AppLifecycleState.inactive), isFalse);
      expect(sm.onLifecycleChanged(AppLifecycleState.paused), isFalse);
      now = now.add(const Duration(seconds: 10));
      expect(sm.onLifecycleChanged(AppLifecycleState.resumed), isFalse);

      sm.onAuthFinished(succeeded: true);
      expect(sm.locked, isFalse);
      expect(sm.privacyCoverVisible, isFalse);
      expect(sm.backgroundedAt, isNull);
    });

    test('dismissed auth debounces immediate re-prompt while staying locked', () {
      var now = DateTime(2026, 12, 23, 14, 0, 0);
      final sm = AppLockStateMachine(
        enabled: true,
        timeoutSeconds: 60,
        initiallyLocked: true,
        now: () => now,
      );

      sm.onAuthStarted();
      sm.onAuthFinished(succeeded: false);
      expect(sm.locked, isTrue);

      now = now.add(const Duration(milliseconds: 300));
      expect(sm.onLifecycleChanged(AppLifecycleState.resumed), isFalse);

      now = now.add(const Duration(milliseconds: 600));
      expect(sm.onLifecycleChanged(AppLifecycleState.resumed), isTrue);
    });

    test('updateConfig(enabled: false) clears lock and cover state', () {
      final sm = AppLockStateMachine(
        enabled: true,
        timeoutSeconds: 60,
        initiallyLocked: true,
      );
      sm.updateConfig(enabled: false, timeoutSeconds: 60);
      expect(sm.locked, isFalse);
      expect(sm.privacyCoverVisible, isFalse);
      expect(sm.backgroundedAt, isNull);
    });
  });

  group('AppLockService', () {
    test('reports available when device supports credentials or biometrics', () async {
      final bothOff = AppLockService(
        backend: _FakeAppLockBackend(deviceSupported: false, biometrics: false),
      );
      expect(await bothOff.isAvailable(), isFalse);

      final pinOnly = AppLockService(
        backend: _FakeAppLockBackend(deviceSupported: true, biometrics: false),
      );
      expect(await pinOnly.isAvailable(), isTrue);

      final bioOnly = AppLockService(
        backend: _FakeAppLockBackend(deviceSupported: false, biometrics: true),
      );
      expect(await bioOnly.isAvailable(), isTrue);
    });

    test('delegates authenticate result cleanly', () async {
      final okBackend = _FakeAppLockBackend(authResult: true);
      final failBackend = _FakeAppLockBackend(authResult: false);
      expect(await AppLockService(backend: okBackend).authenticate(localizedReason: 'r'), isTrue);
      expect(okBackend.authCalls, 1);
      expect(await AppLockService(backend: failBackend).authenticate(localizedReason: 'r'), isFalse);
      expect(failBackend.authCalls, 1);
    });

    test('tracks isAuthenticating while pending and resets even on error', () async {
      final backend = _FakeAppLockBackend();
      backend.pendingAuth = Completer<bool>();
      final service = AppLockService(backend: backend);

      expect(service.isAuthenticating, isFalse);
      final future = service.authenticate(localizedReason: 'verify');
      expect(service.isAuthenticating, isTrue);

      backend.pendingAuth!.complete(true);
      expect(await future, isTrue);
      expect(service.isAuthenticating, isFalse);

      final throwingService = AppLockService(
        backend: _FakeAppLockBackend(throwOnAuth: true),
      );
      await expectLater(
        throwingService.authenticate(localizedReason: 'verify'),
        throwsA(isA<StateError>()),
      );
      expect(throwingService.isAuthenticating, isFalse);
    });

    test('external auth in progress suppresses privacy cover, lock, and re-prompt', () async {
      final backend = _FakeAppLockBackend();
      backend.pendingAuth = Completer<bool>();
      final service = AppLockService(backend: backend);
      final sm = AppLockStateMachine(
        enabled: true,
        timeoutSeconds: 0,
        initiallyLocked: false,
        isExternalAuthActive: () => service.isAuthenticating,
      );

      final authFuture = service.authenticate(localizedReason: 'disable lock');
      expect(sm.onLifecycleChanged(AppLifecycleState.inactive), isFalse);
      expect(sm.privacyCoverVisible, isFalse);
      expect(sm.onLifecycleChanged(AppLifecycleState.paused), isFalse);
      expect(sm.onLifecycleChanged(AppLifecycleState.hidden), isFalse);
      expect(sm.locked, isFalse);
      expect(sm.privacyCoverVisible, isFalse);
      expect(sm.onLifecycleChanged(AppLifecycleState.resumed), isFalse);
      expect(sm.locked, isFalse);

      backend.pendingAuth!.complete(false);
      await authFuture;
      expect(service.isAuthenticating, isFalse);
      expect(sm.locked, isFalse);
      expect(sm.privacyCoverVisible, isFalse);
    });
  });
}
