import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 系统安全存储抽象：
/// - 直连会话静默续登密码 (`direct_jm_secure_password`)：登录写入、退出登录时清除
/// - 登录表单「记住账号密码」凭据 (`jm_remembered_*`)：仅在用户勾选时写入，退出登录保留以便免重填
abstract class SecureCredentialStore {
  Future<String?> readDirectSessionPassword();
  Future<void> writeDirectSessionPassword(String password);
  Future<void> deleteDirectSessionPassword();

  Future<({bool remember, String username, String password})> readRememberedCredentials();
  Future<void> saveRememberedCredentials({
    required String username,
    required String password,
  });
  Future<void> setRememberCredentialsPreference(bool enabled);
  Future<void> clearRememberedCredentials();
}

class FlutterSecureCredentialStore implements SecureCredentialStore {
  static const _kDirectSessionPassword = 'direct_jm_secure_password';
  static const _kRememberedUsername = 'jm_remembered_username';
  static const _kRememberedPassword = 'jm_remembered_password';
  static const _kRememberEnabledPref = 'jm_remember_credentials_enabled';

  static const FlutterSecureStorage _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      encryptedSharedPreferences: true,
      resetOnError: true,
    ),
    wOptions: WindowsOptions(),
  );

  const FlutterSecureCredentialStore();

  @override
  Future<String?> readDirectSessionPassword() async {
    try {
      final value = await _storage.read(key: _kDirectSessionPassword);
      return (value != null && value.isNotEmpty) ? value : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> writeDirectSessionPassword(String password) async {
    try {
      if (password.isEmpty) {
        await _storage.delete(key: _kDirectSessionPassword);
      } else {
        await _storage.write(key: _kDirectSessionPassword, value: password);
      }
    } catch (_) {}
  }

  @override
  Future<void> deleteDirectSessionPassword() async {
    try {
      await _storage.delete(key: _kDirectSessionPassword);
    } catch (_) {}
  }

  @override
  Future<({bool remember, String username, String password})> readRememberedCredentials() async {
    bool remember = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      remember = prefs.getBool(_kRememberEnabledPref) ?? true;
    } catch (_) {}
    if (!remember) {
      return (remember: false, username: '', password: '');
    }
    try {
      final results = await Future.wait<String?>([
        _storage.read(key: _kRememberedUsername),
        _storage.read(key: _kRememberedPassword),
      ]);
      final username = (results[0] ?? '').trim();
      final password = results[1] ?? '';
      return (remember: true, username: username, password: password);
    } catch (_) {
      return (remember: remember, username: '', password: '');
    }
  }

  @override
  Future<void> saveRememberedCredentials({
    required String username,
    required String password,
  }) async {
    final cleanUser = username.trim();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kRememberEnabledPref, true);
    } catch (_) {}
    try {
      if (cleanUser.isNotEmpty) {
        await _storage.write(key: _kRememberedUsername, value: cleanUser);
      }
      if (password.isNotEmpty) {
        await _storage.write(key: _kRememberedPassword, value: password);
      }
    } catch (_) {}
  }

  @override
  Future<void> setRememberCredentialsPreference(bool enabled) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kRememberEnabledPref, enabled);
    } catch (_) {}
    if (!enabled) {
      await clearRememberedCredentials();
    }
  }

  @override
  Future<void> clearRememberedCredentials() async {
    try {
      await Future.wait([
        _storage.delete(key: _kRememberedUsername),
        _storage.delete(key: _kRememberedPassword),
      ]);
    } catch (_) {}
  }
}
