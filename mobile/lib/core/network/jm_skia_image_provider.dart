import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'jm_image_decoder.dart';

/// 基于 Flutter 原生 Skia (C++/NEON) 的条带反混淆 ImageProvider：
/// - 零纯 Dart `package:image` 解码
/// - 零 BMP/JPEG 二次重编码
/// - 零 Isolate 大缓冲拷贝
/// - 使用 `Canvas.drawImageRect` 一步完成条带重排与按 `targetWidth` 缩放
/// - GIF 与多帧动图 WebP/APNG 自动原样透传
class JmUnscrambledImageProvider extends ImageProvider<JmUnscrambledImageProvider> {
  final String cacheKey;
  final Uint8List? bytes;
  final String? filePath;
  final int scrambleNum;
  final int? targetWidth;
  final double scale;

  const JmUnscrambledImageProvider({
    required this.cacheKey,
    this.bytes,
    this.filePath,
    required this.scrambleNum,
    this.targetWidth,
    this.scale = 1.0,
  }) : assert(bytes != null || filePath != null, 'Either bytes or filePath must be provided');

  @override
  Future<JmUnscrambledImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<JmUnscrambledImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    JmUnscrambledImageProvider key,
    ImageDecoderCallback decode,
  ) {
    if (key.scrambleNum <= 0) {
      return MultiFrameImageStreamCompleter(
        codec: _loadPassthroughCodec(key),
        scale: key.scale,
        debugLabel: key.cacheKey,
      );
    }
    return MultiFrameImageStreamCompleter(
      codec: _loadUnscrambledCodec(key),
      scale: key.scale,
      debugLabel: key.cacheKey,
    );
  }

  Future<Uint8List> _readRawBytes(JmUnscrambledImageProvider key) async {
    final mem = key.bytes;
    if (mem != null && mem.isNotEmpty) return mem;
    final path = key.filePath;
    if (path == null || path.isEmpty) {
      throw StateError('Missing image source for ${key.cacheKey}');
    }
    return File(path).readAsBytes();
  }

  Future<ui.Codec> _loadPassthroughCodec(JmUnscrambledImageProvider key) async {
    final raw = await _readRawBytes(key);
    if (raw.isEmpty) {
      throw StateError('Empty image bytes for ${key.cacheKey}');
    }
    if (JmImageDecoder.isGifBytes(raw)) {
      return ui.instantiateImageCodec(raw);
    }
    final tw = key.targetWidth;
    return ui.instantiateImageCodec(
      raw,
      targetWidth: (tw != null && tw > 0) ? tw : null,
    );
  }

  Future<ui.Codec> _loadUnscrambledCodec(JmUnscrambledImageProvider key) async {
    final raw = await _readRawBytes(key);
    if (raw.isEmpty) {
      throw StateError('Empty image bytes for ${key.cacheKey}');
    }
    if (JmImageDecoder.isGifBytes(raw)) {
      return ui.instantiateImageCodec(raw);
    }

    final codec = await ui.instantiateImageCodec(raw);
    if (codec.frameCount > 1) {
      // 多帧动图（如动态 WebP / APNG）原样交回引擎播放，不做条带重排
      return codec;
    }

    ui.Image? srcImage;
    ui.Picture? picture;
    try {
      final frame = await codec.getNextFrame();
      srcImage = frame.image;
      final w = srcImage.width;
      final h = srcImage.height;
      final num = key.scrambleNum;

      if (w <= 0 || h < num || num <= 0) {
        final out = srcImage;
        srcImage = null;
        return _SingleImageCodec(out);
      }

      final tw = key.targetWidth;
      final outW = (tw != null && tw > 0 && tw < w) ? tw : w;
      final scaleY = outW / w;
      final outH = math.max(1, (h * scaleY).round());

      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(
        recorder,
        ui.Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
      );
      final paint = ui.Paint()
        ..isAntiAlias = false
        ..filterQuality = (outW == w) ? ui.FilterQuality.none : ui.FilterQuality.medium;

      final over = h % num;
      final baseMove = h ~/ num;
      final srcW = w.toDouble();
      final dstW = outW.toDouble();

      for (var i = 0; i < num; i++) {
        final ySrc = h - (baseMove * (i + 1)) - over;
        final yDst = baseMove * i + (i == 0 ? 0 : over);
        final sliceH = i == 0 ? baseMove + over : baseMove;

        // 相邻条带共享同一整数舍入边界，避免缩放后出现 1px 接缝
        final dstTop = (yDst * scaleY).round().toDouble();
        final dstBottom = (i == num - 1)
            ? outH.toDouble()
            : ((yDst + sliceH) * scaleY).round().toDouble();
        if (dstBottom <= dstTop) continue;

        canvas.drawImageRect(
          srcImage,
          ui.Rect.fromLTWH(0, ySrc.toDouble(), srcW, sliceH.toDouble()),
          ui.Rect.fromLTRB(0, dstTop, dstW, dstBottom),
          paint,
        );
      }

      picture = recorder.endRecording();
      final outImage = await picture.toImage(outW, outH);
      return _SingleImageCodec(outImage);
    } finally {
      picture?.dispose();
      srcImage?.dispose();
      codec.dispose();
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is JmUnscrambledImageProvider &&
        other.cacheKey == cacheKey &&
        other.scrambleNum == scrambleNum &&
        other.targetWidth == targetWidth &&
        other.scale == scale;
  }

  @override
  int get hashCode => Object.hash(cacheKey, scrambleNum, targetWidth, scale);

  @override
  String toString() =>
      'JmUnscrambledImageProvider($cacheKey, scramble=$scrambleNum, w=$targetWidth, scale=$scale)';
}

/// 包装已生成单帧 `ui.Image` 的轻量 Codec，由 `MultiFrameImageStreamCompleter` 接管释放生命周期。
class _SingleImageCodec implements ui.Codec {
  ui.Image? _image;
  bool _disposed = false;

  _SingleImageCodec(ui.Image image) : _image = image;

  @override
  int get frameCount => 1;

  @override
  int get repetitionCount => 0;

  @override
  Future<ui.FrameInfo> getNextFrame() {
    final img = _image;
    if (_disposed || img == null) {
      return Future<ui.FrameInfo>.error(StateError('Codec already disposed or consumed'));
    }
    _image = null;
    return SynchronousFuture<ui.FrameInfo>(_StaticFrameInfo(img));
  }

  @override
  void dispose() {
    _disposed = true;
    _image?.dispose();
    _image = null;
  }
}

class _StaticFrameInfo implements ui.FrameInfo {
  @override
  final Duration duration = Duration.zero;

  @override
  final ui.Image image;

  _StaticFrameInfo(this.image);
}
