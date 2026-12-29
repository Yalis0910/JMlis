import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'plugin_url_guard.dart';

/// Encrypted per-plugin credential & cookie storage interface.
abstract class PluginSecureStorage {
  Future<String?> read(String pluginKey, String slot);
  Future<void> write(String pluginKey, String slot, String value);
  Future<void> delete(String pluginKey, String slot);
  Future<void> clearPlugin(String pluginKey);
}

class FlutterPluginSecureStorage implements PluginSecureStorage {
  static const _prefix = 'jmlis_plugin_sec_';
  static const _indexSlot = '__slots__';

  static const FlutterSecureStorage _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      encryptedSharedPreferences: true,
      resetOnError: true,
    ),
    wOptions: WindowsOptions(),
  );

  // Serializes slot-index read-modify-write operations per pluginKey so
  // concurrent writes/deletes cannot orphan stored credentials.
  static final Map<String, Future<void>> _locks = {};

  const FlutterPluginSecureStorage();

  String _fullKey(String pluginKey, String slot) {
    final safeKey = PluginUrlGuard.validatePluginKey(pluginKey);
    // Use '.' separator because pluginKey allows '_' and '-' but forbids '.'.
    return '$_prefix$safeKey.$slot';
  }

  Future<T> _withLock<T>(String pluginKey, Future<T> Function() action) async {
    final safeKey = PluginUrlGuard.validatePluginKey(pluginKey);
    final prev = _locks[safeKey] ?? Future<void>.value();
    final completer = Completer<void>();
    final chained = prev.then((_) => completer.future, onError: (_) => completer.future);
    _locks[safeKey] = chained;
    try {
      await prev.catchError((_) {});
      return await action();
    } finally {
      if (!completer.isCompleted) completer.complete();
      if (identical(_locks[safeKey], chained)) {
        _locks.remove(safeKey);
      }
    }
  }

  Future<Set<String>> _readSlotIndex(String pluginKey) async {
    try {
      final raw = await _storage.read(key: _fullKey(pluginKey, _indexSlot));
      if (raw == null || raw.isEmpty) return <String>{};
      final list = jsonDecode(raw);
      if (list is List) {
        return list.map((e) => e.toString()).where((e) => e.isNotEmpty).toSet();
      }
    } catch (_) {}
    return <String>{};
  }

  Future<void> _writeSlotIndex(String pluginKey, Set<String> slots) async {
    try {
      if (slots.isEmpty) {
        await _storage.delete(key: _fullKey(pluginKey, _indexSlot));
      } else {
        await _storage.write(
          key: _fullKey(pluginKey, _indexSlot),
          value: jsonEncode(slots.toList(growable: false)),
        );
      }
    } catch (_) {}
  }

  @override
  Future<String?> read(String pluginKey, String slot) async {
    try {
      return await _storage.read(key: _fullKey(pluginKey, slot));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String pluginKey, String slot, String value) {
    return _withLock(pluginKey, () async {
      final key = _fullKey(pluginKey, slot);
      await _storage.write(key: key, value: value);
      if (slot != _indexSlot) {
        final slots = await _readSlotIndex(pluginKey);
        if (slots.add(slot)) {
          await _writeSlotIndex(pluginKey, slots);
        }
      }
    });
  }

  @override
  Future<void> delete(String pluginKey, String slot) {
    return _withLock(pluginKey, () async {
      final key = _fullKey(pluginKey, slot);
      try {
        await _storage.delete(key: key);
      } catch (_) {}
      if (slot != _indexSlot) {
        final slots = await _readSlotIndex(pluginKey);
        if (slots.remove(slot)) {
          await _writeSlotIndex(pluginKey, slots);
        }
      }
    });
  }

  @override
  Future<void> clearPlugin(String pluginKey) {
    return _withLock(pluginKey, () async {
      final safeKey = PluginUrlGuard.validatePluginKey(pluginKey);
      final slots = await _readSlotIndex(safeKey);
      for (final slot in slots) {
        try {
          await _storage.delete(key: _fullKey(safeKey, slot));
        } catch (_) {}
      }
      try {
        await _storage.delete(key: _fullKey(safeKey, _indexSlot));
      } catch (_) {}
    });
  }
}

/// In-memory implementation for unit tests.
class InMemoryPluginSecureStorage implements PluginSecureStorage {
  final Map<String, Map<String, String>> _data = {};

  @override
  Future<String?> read(String pluginKey, String slot) async {
    final safeKey = PluginUrlGuard.validatePluginKey(pluginKey);
    return _data[safeKey]?[slot];
  }

  @override
  Future<void> write(String pluginKey, String slot, String value) async {
    final safeKey = PluginUrlGuard.validatePluginKey(pluginKey);
    (_data[safeKey] ??= {})[slot] = value;
  }

  @override
  Future<void> delete(String pluginKey, String slot) async {
    final safeKey = PluginUrlGuard.validatePluginKey(pluginKey);
    _data[safeKey]?.remove(slot);
  }

  @override
  Future<void> clearPlugin(String pluginKey) async {
    final safeKey = PluginUrlGuard.validatePluginKey(pluginKey);
    _data.remove(safeKey);
  }

  bool hasAnyData(String pluginKey) {
    final map = _data[pluginKey];
    return map != null && map.isNotEmpty;
  }
}
