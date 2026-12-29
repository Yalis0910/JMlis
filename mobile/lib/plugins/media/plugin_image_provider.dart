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
          decodedBody = Uint8List(body.length);
          for (var i = 0; i < body.length; i++) {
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
    final bucket = MediaDiskCache.pluginBucketName(pluginKey);
    final effectiveKey = cacheKey.trim().isNotEmpty ? cacheKey : 'url|$pluginKey|$url';
    final scrambleNum = (transform?.type == 'unscramble-strips') ? (transform?.segments ?? 0) : 0;

    final hit = await _diskCache.getFile(bucket, effectiveKey);
    if (hit != null) {
      final bytes = await hit.readAsBytes();
      if (bytes.isNotEmpty) {
        return (bytes: bytes, scrambleNum: scrambleNum, file: hit);
      }
      await _diskCache.invalidate(bucket, effectiveKey);
    }

    final raw = await bridge.fetchBinaryBytes(
      url: url,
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

  Future<File?> fetchCoverFile({
    required String pluginKey,
    required PluginHostBridge bridge,
    required String url,
    Map<String, String> headers = const {},
    PluginImageDecrypt? decrypt,
  }) async {
    if (url.trim().isEmpty) return null;
    try {
      final res = await fetchAndCacheImage(
        pluginKey: pluginKey,
        bridge: bridge,
        url: url,
        cacheKey: 'cover|$pluginKey|$url',
        headers: headers,
        decrypt: decrypt,
      );
      return res.file;
    } catch (_) {
      return null;
    }
  }
}
