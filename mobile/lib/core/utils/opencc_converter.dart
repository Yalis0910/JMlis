import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class _TrieNode {
  final Map<int, _TrieNode> children = <int, _TrieNode>{};
  String? value;
}

class _OpenCcTrie {
  final _TrieNode root = _TrieNode();

  void addWord(String source, String replacement) {
    if (source.isEmpty) return;
    var node = root;
    for (final cp in source.runes) {
      node = node.children.putIfAbsent(cp, _TrieNode.new);
    }
    node.value = replacement;
  }

  void loadSerializedDict(String serialized) {
    if (serialized.isEmpty) return;
    final entries = serialized.split('|');
    for (final entry in entries) {
      final sep = entry.indexOf(' ');
      if (sep <= 0 || sep >= entry.length - 1) continue;
      final source = entry.substring(0, sep);
      final replacement = entry.substring(sep + 1);
      addWord(source, replacement);
    }
  }

  void loadDictGroup(List<String> dicts) {
    for (var i = dicts.length - 1; i >= 0; i--) {
      loadSerializedDict(dicts[i]);
    }
  }

  ({int end, String value})? _matchPrefix(String s, int start) {
    final len = s.length;
    var current = root;
    var matchedEnd = 0;
    String? matchedVal;
    for (var j = start; j < len;) {
      final cp = _codePointAt(s, j);
      j += cp > 0xFFFF ? 2 : 1;
      final next = current.children[cp];
      if (next == null) break;
      current = next;
      final v = current.value;
      if (v != null) {
        matchedEnd = j;
        matchedVal = v;
      }
    }
    if (matchedEnd > 0 && matchedVal != null) {
      return (end: matchedEnd, value: matchedVal);
    }
    return null;
  }

  List<String> segment(String s) {
    final n = s.length;
    final segments = <String>[];
    int? origStart;
    for (var i = 0; i < n;) {
      final matched = _matchPrefix(s, i);
      if (matched != null) {
        if (origStart != null) {
          segments.add(s.substring(origStart, i));
          origStart = null;
        }
        segments.add(s.substring(i, matched.end));
        i = matched.end;
      } else {
        origStart ??= i;
        i += _unmatchedLength(s, i);
      }
    }
    if (origStart != null) {
      segments.add(s.substring(origStart, n));
    }
    return segments;
  }

  String convert(String s) {
    final n = s.length;
    final buf = StringBuffer();
    int? origStart;
    for (var i = 0; i < n;) {
      final matched = _matchPrefix(s, i);
      if (matched != null) {
        if (origStart != null) {
          buf.write(s.substring(origStart, i));
          origStart = null;
        }
        buf.write(matched.value);
        i = matched.end;
      } else {
        origStart ??= i;
        i += _unmatchedLength(s, i);
      }
    }
    if (origStart != null) {
      buf.write(s.substring(origStart, n));
    }
    return buf.toString();
  }
}

int _codePointAt(String s, int index) {
  final first = s.codeUnitAt(index);
  if (first >= 0xD800 && first <= 0xDBFF && index + 1 < s.length) {
    final second = s.codeUnitAt(index + 1);
    if (second >= 0xDC00 && second <= 0xDFFF) {
      return 0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00);
    }
  }
  return first;
}

int _codePointLength(String s, int index) => _codePointAt(s, index) > 0xFFFF ? 2 : 1;

int _idsArity(int cp) {
  if (cp >= 0x2FF0 && cp <= 0x2FF1) return 2;
  if (cp >= 0x2FF2 && cp <= 0x2FF3) return 3;
  if (cp >= 0x2FF4 && cp <= 0x2FFF) return 2;
  return 0;
}

int _idsEnd(String s, int index) {
  final cp = _codePointAt(s, index);
  final arity = _idsArity(cp);
  if (arity == 0) return 0;
  var end = index + _codePointLength(s, index);
  for (var i = 0; i < arity; i++) {
    if (end >= s.length) return 0;
    final childEnd = _idsEnd(s, end);
    end = childEnd > 0 ? childEnd : end + _codePointLength(s, end);
  }
  return end;
}

int _unmatchedLength(String s, int index) {
  final idsEnd = _idsEnd(s, index);
  if (idsEnd > index) return idsEnd - index;
  return _codePointLength(s, index);
}

/// 纯 Dart 实现的 OpenCC 繁转简引擎（内置 tw2sp 词库与 LRU 缓存）。
class OpenCcConverter {
  final _OpenCcTrie _normalizer;
  final _OpenCcTrie _segmenter;
  final _OpenCcTrie _stage1;
  final _OpenCcTrie _stage2;

  OpenCcConverter._(
    this._normalizer,
    this._segmenter,
    this._stage1,
    this._stage2,
  );

  static OpenCcConverter fromJsonString(String rawJson) {
    final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
    List<String> readGroup(String key) =>
        ((decoded[key] as List?) ?? const []).map((e) => '$e').toList(growable: false);

    final normalizer = _OpenCcTrie()..loadDictGroup(readGroup('norm'));
    final segmenter = _OpenCcTrie()..loadDictGroup(readGroup('seg'));
    final stage1 = _OpenCcTrie()..loadDictGroup(readGroup('stage1'));
    final stage2 = _OpenCcTrie()..loadDictGroup(readGroup('stage2'));
    return OpenCcConverter._(normalizer, segmenter, stage1, stage2);
  }

  String convert(String input) {
    if (input.isEmpty) return input;
    final normalized = _normalizer.convert(input);
    final segments = _segmenter.segment(normalized);
    if (segments.length == 1) {
      return _stage2.convert(_stage1.convert(segments.first));
    }
    final buf = StringBuffer();
    for (final seg in segments) {
      buf.write(_stage2.convert(_stage1.convert(seg)));
    }
    return buf.toString();
  }
}

/// 全局 OpenCC 管理器，负责异步在后台 Isolate 初始化词典并缓存短文本结果。
class OpenCcManager {
  OpenCcManager._();

  static final OpenCcManager instance = OpenCcManager._();

  static const String assetPath = 'assets/opencc/tw2sp.json';
  static const int _maxCacheEntries = 2000;

  OpenCcConverter? _converter;
  Future<void>? _initFuture;
  final Map<String, String> _cache = <String, String>{};
  final ValueNotifier<int> readyVersion = ValueNotifier<int>(0);

  bool get isReady => _converter != null;

  @visibleForTesting
  void loadFromJsonStringForTest(String rawJson) {
    _converter = OpenCcConverter.fromJsonString(rawJson);
    _cache.clear();
    readyVersion.value += 1;
  }

  Future<void> ensureInitialized() {
    if (_converter != null) return Future<void>.value();
    return _initFuture ??= _loadAsync();
  }

  Future<void> _loadAsync() async {
    try {
      final rawJson = await rootBundle.loadString(assetPath);
      final converter = await Isolate.run(() => OpenCcConverter.fromJsonString(rawJson));
      _converter = converter;
      _cache.clear();
      readyVersion.value += 1;
    } catch (_) {
      _initFuture = null;
    }
  }

  static bool _isAsciiOnly(String s) {
    for (var i = 0; i < s.length; i++) {
      if (s.codeUnitAt(i) > 0x7F) return false;
    }
    return true;
  }

  /// 同步将繁体文本转为简体。词典未加载或纯 ASCII 文本时原样返回。
  String convert(String text) {
    if (text.isEmpty || _isAsciiOnly(text)) return text;
    final conv = _converter;
    if (conv == null) return text;

    final cached = _cache.remove(text);
    if (cached != null) {
      _cache[text] = cached;
      return cached;
    }

    final result = conv.convert(text);
    if (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[text] = result;
    return result;
  }
}
