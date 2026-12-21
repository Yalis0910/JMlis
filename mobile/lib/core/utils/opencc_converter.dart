import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class _TrieNode {
  Map<int, _TrieNode>? children;
  String? value;
  bool isSegEntry = false;
}

class _OpenCcTrie {
  final _TrieNode root = _TrieNode();

  void addWord(String source, String replacement, {bool markSeg = false}) {
    if (source.isEmpty) return;
    var node = root;
    for (final cp in source.runes) {
      final map = node.children ??= <int, _TrieNode>{};
      node = map.putIfAbsent(cp, _TrieNode.new);
    }
    node.value = replacement;
    if (markSeg) {
      node.isSegEntry = true;
    }
  }

  void loadSerializedDict(String serialized, {bool markSeg = false}) {
    if (serialized.isEmpty) return;
    final entries = serialized.split('|');
    for (final entry in entries) {
      final sep = entry.indexOf(' ');
      if (sep <= 0 || sep >= entry.length - 1) continue;
      final source = entry.substring(0, sep);
      final replacement = entry.substring(sep + 1);
      addWord(source, replacement, markSeg: markSeg);
    }
  }

  void loadDictGroup(List<String> dicts, {int markSegPrefixCount = 0}) {
    for (var i = dicts.length - 1; i >= 0; i--) {
      loadSerializedDict(dicts[i], markSeg: i < markSegPrefixCount);
    }
  }

  ({int end, String value})? _matchPrefix(String s, int start, {bool segOnly = false}) {
    final len = s.length;
    var current = root;
    var matchedEnd = 0;
    String? matchedVal;
    for (var j = start; j < len;) {
      final map = current.children;
      if (map == null) break;
      final cp = _codePointAt(s, j);
      j += cp > 0xFFFF ? 2 : 1;
      final next = map[cp];
      if (next == null) break;
      current = next;
      final v = current.value;
      if (v != null && (!segOnly || current.isSegEntry)) {
        matchedEnd = j;
        matchedVal = v;
      }
    }
    if (matchedEnd > 0 && matchedVal != null) {
      return (end: matchedEnd, value: matchedVal);
    }
    return null;
  }

  List<String> segment(String s, {bool segOnly = false}) {
    final n = s.length;
    final segments = <String>[];
    int? origStart;
    for (var i = 0; i < n;) {
      final matched = _matchPrefix(s, i, segOnly: segOnly);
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
  final _OpenCcTrie? _segmenter;
  final bool _segFromStage1;
  final _OpenCcTrie _stage1;
  final _OpenCcTrie _stage2;

  OpenCcConverter._(
    this._normalizer,
    this._segmenter,
    this._segFromStage1,
    this._stage1,
    this._stage2,
  );

  static OpenCcConverter fromJsonString(String rawJson) {
    final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
    List<String> readGroup(String key) =>
        ((decoded[key] as List?) ?? const []).map((e) => '$e').toList(growable: false);

    final normGroup = readGroup('norm');
    final stage1Group = readGroup('stage1');
    final stage2Group = readGroup('stage2');
    final segGroup = readGroup('seg');
    final rawSegCount = decoded['seg_from_stage1_count'];
    final segCount = (segGroup.isEmpty && rawSegCount is int && rawSegCount > 0) ? rawSegCount : 0;

    final normalizer = _OpenCcTrie()..loadDictGroup(normGroup);
    final segmenter = segGroup.isNotEmpty ? (_OpenCcTrie()..loadDictGroup(segGroup)) : null;
    final stage1 = _OpenCcTrie()..loadDictGroup(stage1Group, markSegPrefixCount: segCount);
    final stage2 = _OpenCcTrie()..loadDictGroup(stage2Group);
    return OpenCcConverter._(normalizer, segmenter, segCount > 0, stage1, stage2);
  }

  String convert(String input) {
    if (input.isEmpty) return input;
    final normalized = _normalizer.convert(input);
    final segments = _segmenter != null
        ? _segmenter.segment(normalized)
        : (_segFromStage1 ? _stage1.segment(normalized, segOnly: true) : <String>[normalized]);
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

/// 全局 OpenCC 管理器，负责异步在后台 Isolate 初始化词典（繁→简 tw2sp + 简→繁 s2twp）并缓存转换结果。
class OpenCcManager {
  OpenCcManager._();

  static final OpenCcManager instance = OpenCcManager._();

  static const String assetPath = 'assets/opencc/tw2sp.json';
  static const String tradAssetPath = 'assets/opencc/s2twp.json.gz';
  static const int _maxCacheEntries = 2000;

  OpenCcConverter? _converter;
  OpenCcConverter? _tradConverter;
  Future<void>? _initFuture;
  Future<void>? _tradInitFuture;
  final Map<String, String> _cache = <String, String>{};
  final Map<String, String> _tradCache = <String, String>{};
  final ValueNotifier<int> readyVersion = ValueNotifier<int>(0);

  bool get isReady => _converter != null;
  bool get isTraditionalReady => _tradConverter != null;

  @visibleForTesting
  void loadFromJsonStringForTest(String rawJson) {
    _converter = OpenCcConverter.fromJsonString(rawJson);
    _cache.clear();
    readyVersion.value += 1;
  }

  @visibleForTesting
  void loadTraditionalFromJsonStringForTest(String rawJson) {
    _tradConverter = OpenCcConverter.fromJsonString(rawJson);
    _tradCache.clear();
    readyVersion.value += 1;
  }

  Future<void> ensureInitialized() {
    if (_converter != null) return Future<void>.value();
    return _initFuture ??= _loadAsync();
  }

  Future<void> ensureTraditionalInitialized() {
    if (_tradConverter != null) return Future<void>.value();
    return _tradInitFuture ??= _loadTraditionalAsync();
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

  Future<void> _loadTraditionalAsync() async {
    try {
      final data = await rootBundle.load(tradAssetPath);
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final converter = await Isolate.run(() {
        final rawJson = utf8.decode(gzip.decode(bytes));
        return OpenCcConverter.fromJsonString(rawJson);
      });
      _tradConverter = converter;
      _tradCache.clear();
      readyVersion.value += 1;
    } catch (_) {
      _tradInitFuture = null;
    }
  }

  static bool _isAsciiOnly(String s) {
    for (var i = 0; i < s.length; i++) {
      if (s.codeUnitAt(i) > 0x7F) return false;
    }
    return true;
  }

  String _convertWith(OpenCcConverter? conv, Map<String, String> cache, String text) {
    if (text.isEmpty || _isAsciiOnly(text) || conv == null) return text;

    // 跳过超长整章文本缓存，避免长时间阅读小说导致内存膨胀
    if (text.length > 4096) {
      return conv.convert(text);
    }

    final cached = cache.remove(text);
    if (cached != null) {
      cache[text] = cached;
      return cached;
    }

    final result = conv.convert(text);
    if (cache.length >= _maxCacheEntries) {
      cache.remove(cache.keys.first);
    }
    cache[text] = result;
    return result;
  }

  /// 同步将繁体文本转为简体（tw2sp）。词典未加载或纯 ASCII 文本时原样返回。
  String convert(String text) => _convertWith(_converter, _cache, text);

  /// 同步将简体文本转为繁体（s2twp）。词典未加载或纯 ASCII 文本时原样返回。
  String convertToTraditional(String text) => _convertWith(_tradConverter, _tradCache, text);
}
