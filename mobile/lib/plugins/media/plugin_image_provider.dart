import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:encrypt/encrypt.dart' as enc;

import '../../core/network/jm_image_decoder.dart';
import '../../core/storage/media_disk_cache.dart';
import '../models/plugin_models.dart';
import '../runtime/plugin_host_bridge.dart';

/// Fetches, validates, decrypts, and caches plugin images in per-plugin
/// `MediaDiskCache` buckets (`plugins/<pluginKey>/`).
class PluginImageService {
  static const int maxImageBytes = 20 * 1024 * 1024; // 20 MiB

  final MediaDiskCache? _customDiskCache;

  const PluginImageService({MediaDiskCache? diskCache})
      : _customDiskCache = diskCache;

  MediaDiskCache get _diskCache => _customDiskCache ?? MediaDiskCache.instance;

  static Uint8List decryptBytesIfNeeded(
    Uint8List raw,
    PluginImageDecrypt? decrypt,
  ) {
    if (decrypt == null || raw.isEmpty) return raw;
    try {
      final offset = decrypt.offset.clamp(0, raw.length);
      final prefix = offset > 0 ? raw.sublist(0, offset) : Uint8List(0);
      final body = offset > 0 ? raw.sublist(offset) : raw;
      Uint8List decodedBody;
      switch (decrypt.type) {
        case 'xor':
          final key = base64Decode(base64.normalize(decrypt.keyBase64.trim()));
          if (key.isEmpty) return raw;
          final limit = decrypt.maxBytes > 0
              ? decrypt.maxBytes.clamp(0, body.length)
              : body.length;
          if (limit == 0) return raw;
          decodedBody = Uint8List.fromList(body);
          for (var i = 0; i < limit; i++) {
            decodedBody[i] = body[i] ^ key[i % key.length];
          }
          break;
        case 'aes-cbc':
          if (body.isEmpty) {
            throw const PluginException(PluginErrorCode.parse, '图片密文为空');
          }
          final key = base64Decode(base64.normalize(decrypt.keyBase64.trim()));
          final iv = base64Decode(base64.normalize(decrypt.ivBase64.trim()));
          final decrypter = enc.Encrypter(enc.AES(enc.Key(key), mode: enc.AESMode.cbc));
          decodedBody = Uint8List.fromList(decrypter.decryptBytes(enc.Encrypted(body), iv: enc.IV(iv)));
          break;
        default:
          return raw;
      }
      if (prefix.isEmpty) return decodedBody;
      final combined = Uint8List(prefix.length + decodedBody.length);
      combined.setRange(0, prefix.length, prefix);
      combined.setRange(prefix.length, combined.length, decodedBody);
      return combined;
    } on PluginException {
      rethrow;
    } catch (e) {
      throw PluginException(PluginErrorCode.parse, '图片解密失败: $e');
    }
  }

  /// Normalizes malformed plugin image URLs (e.g. `////host/...`, `https:////host/...`,
  /// root-relative paths when [fallbackOrigin] is supplied, or bare spaces).
  static String normalizeImageUrl(
    String raw, {
    String? fallbackOrigin,
    bool upgradeHttpToHttps = false,
  }) {
    var out = raw.trim();
    if (out.isEmpty) return '';
    if (out.startsWith('//')) {
      final stripped = out.replaceFirst(RegExp(r'^/+'), '');
      if (stripped.isEmpty || stripped.startsWith('?') || stripped.startsWith('#')) {
        return '';
      }
      out = 'https://$stripped';
    } else if (RegExp(r'^(https?):/{3,}[^/?#]', caseSensitive: false).hasMatch(out)) {
      out = out.replaceFirstMapped(
        RegExp(r'^(https?):/+', caseSensitive: false),
        (m) => '${m.group(1)!.toLowerCase()}://',
      );
    } else if (out.startsWith('/') && fallbackOrigin != null && fallbackOrigin.trim().isNotEmpty) {
      final base = Uri.tryParse(fallbackOrigin.trim());
      if (base != null &&
          (base.scheme == 'https' || base.scheme == 'http') &&
          base.host.isNotEmpty) {
        final sanitized = out
            .replaceAll(' ', '%20')
            .replaceAll('[', '%5B')
            .replaceAll(']', '%5D')
            .replaceAllMapped(RegExp(r'%(?![0-9A-Fa-f]{2})'), (_) => '%25');
        try {
          out = base.resolve(sanitized).toString();
        } catch (_) {
          return '';
        }
      }
    }
    if (upgradeHttpToHttps && out.toLowerCase().startsWith('http://')) {
      out = 'https://${out.substring(7)}';
    }
    if (out.contains(' ')) {
      out = out.replaceAll(' ', '%20');
    }
    return out;
  }

  /// Fetches and caches a plugin image, returning bytes + strip scramble segments.
  Future<({Uint8List bytes, int scrambleNum, File file})> fetchAndCacheImage({
    required String pluginKey,
    required PluginHostBridge bridge,
    required String url,
    required String cacheKey,
    Map<String, String> headers = const {},
    PluginImageDecrypt? decrypt,
    PluginImageTransform? transform,
    String invocationId = '',
    CancelToken? cancelToken,
  }) async {
    final normalizedUrl = normalizeImageUrl(url, upgradeHttpToHttps: false);
    final bucket = MediaDiskCache.pluginBucketName(pluginKey);
    final effectiveKey =
        cacheKey.trim().isNotEmpty ? cacheKey : 'url|$pluginKey|$normalizedUrl';
    final scrambleNum = (transform?.type == 'unscramble-strips') ? (transform?.segments ?? 0) : 0;

    final hit = await _diskCache.getFile(bucket, effectiveKey);
    if (hit != null) {
      final bytes = await hit.readAsBytes();
      if (bytes.isNotEmpty && JmImageDecoder.isSupportedImageBytes(bytes)) {
        return (bytes: bytes, scrambleNum: scrambleNum, file: hit);
      }
      await _diskCache.invalidate(bucket, effectiveKey);
    }

    final raw = await bridge.fetchBinaryBytes(
      url: normalizedUrl,
      headers: headers,
      maxBytes: maxImageBytes,
      invocationId: invocationId,
      cancelToken: cancelToken,
    );
    final processed = decryptBytesIfNeeded(raw, decrypt);
    if (processed.length > maxImageBytes) {
      throw const PluginException(PluginErrorCode.blocked, '解密后图片超出大小上限 (20 MiB)');
    }
    if (!JmImageDecoder.isSupportedImageBytes(processed)) {
      throw const PluginException(PluginErrorCode.parse, '响应内容不是有效图片格式');
    }
    final saved = await _diskCache.putBytes(bucket, effectiveKey, processed);
    return (bytes: processed, scrambleNum: scrambleNum, file: saved);
  }

  File? peekCachedCoverSync({
    required String pluginKey,
    required String url,
    List<String> fallbackUrls = const [],
    String? fallbackOrigin,
  }) {
    String bucket;
    try {
      bucket = MediaDiskCache.pluginBucketName(pluginKey);
    } catch (_) {
      return null;
    }
    final seen = <String>{};
    for (final raw in [url, ...fallbackUrls]) {
      final normalized = normalizeImageUrl(
        raw,
        fallbackOrigin: fallbackOrigin,
        upgradeHttpToHttps: true,
      );
      if (normalized.isEmpty || !seen.add(normalized)) continue;
      final hit = _diskCache.peekFileSync(bucket, 'cover|$pluginKey|$normalized');
      if (hit != null) return hit;
    }
    return null;
  }

  Future<void> invalidateCachedCover({
    required String pluginKey,
    required String url,
    String? fallbackOrigin,
  }) async {
    final normalized = normalizeImageUrl(
      url,
      fallbackOrigin: fallbackOrigin,
      upgradeHttpToHttps: true,
    );
    if (normalized.isEmpty) return;
    try {
      final bucket = MediaDiskCache.pluginBucketName(pluginKey);
      await _diskCache.invalidate(bucket, 'cover|$pluginKey|$normalized');
    } catch (_) {}
  }

  Future<File?> fetchCoverFile({
    required String pluginKey,
    required PluginHostBridge bridge,
    required String url,
    List<String> fallbackUrls = const [],
    String? fallbackOrigin,
    Map<String, String> headers = const {},
    PluginImageDecrypt? decrypt,
  }) async {
    final candidates = <String>[];
    final seen = <String>{};
    for (final raw in [url, ...fallbackUrls]) {
      final normalized = normalizeImageUrl(
        raw,
        fallbackOrigin: fallbackOrigin,
        upgradeHttpToHttps: true,
      );
      if (normalized.isNotEmpty && seen.add(normalized)) {
        candidates.add(normalized);
      }
    }
    if (candidates.isEmpty) return null;
    for (final candidate in candidates) {
      try {
        final res = await fetchAndCacheImage(
          pluginKey: pluginKey,
          bridge: bridge,
          url: candidate,
          cacheKey: 'cover|$pluginKey|$candidate',
          headers: headers,
          decrypt: decrypt,
        );
        return res.file;
      } catch (_) {
        continue;
      }
    }
    return null;
  }
}
