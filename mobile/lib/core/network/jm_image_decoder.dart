import 'dart:async';
import 'dart:collection';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:image/image.dart' as img;

import '../platform/platform_capabilities.dart';
import '../utils/worker_pool.dart';
import 'jm_crypto.dart';

class _DecodeGate {
  final int maxConcurrent;
  int _active = 0;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  _DecodeGate(this.maxConcurrent);

  Future<T> run<T>(Future<T> Function() task) async {
    if (_active >= maxConcurrent) {
      final c = Completer<void>();
      _waiters.add(c);
      await c.future;
    } else {
      _active++;
    }
    try {
      return await task();
    } finally {
      if (_waiters.isNotEmpty) {
        _waiters.removeFirst().complete();
      } else {
        _active--;
      }
    }
  }
}

class _StripWorkerArgs {
  final TransferableTypedData data;
  final int num;
  final bool fastBmp;

  const _StripWorkerArgs(this.data, this.num, this.fastBmp);
}

class _RgbaEncodeArgs {
  final TransferableTypedData rgba;
  final int width;
  final int height;
  final int quality;

  const _RgbaEncodeArgs(this.rgba, this.width, this.height, this.quality);
}

TransferableTypedData _decodeStripsWorkerEntry(_StripWorkerArgs args) {
  final raw = args.data.materialize().asUint8List();
  final out = JmImageDecoder.decodeStripsSync(raw, args.num, fastBmp: args.fastBmp);
  return TransferableTypedData.fromList(<Uint8List>[out]);
}

TransferableTypedData _encodeRgbaJpegWorkerEntry(_RgbaEncodeArgs args) {
  final rgba = args.rgba.materialize().asUint8List();
  final image = img.Image.fromBytes(
    width: args.width,
    height: args.height,
    bytes: rgba.buffer,
    bytesOffset: rgba.offsetInBytes,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  final encoded = Uint8List.fromList(img.encodeJpg(image, quality: args.quality));
  return TransferableTypedData.fromList(<Uint8List>[encoded]);
}

class JmImageDecoder {
  static const int scramble268850 = 268850;
  static const int scramble421926 = 421926;
  static const int _maxSkiaReadbackPixels = 20 * 1024 * 1024; // ~80MB RGBA ceiling
  static final _DecodeGate _skiaOfflineGate = _DecodeGate(isDesktopPlatform ? 2 : 1);

  static bool isGifUrl(String url) {
    final cleanUrl = url.split('?').first.split('#').first.trim().toLowerCase();
    return cleanUrl.endsWith('.gif');
  }

  static bool isGifBytes(Uint8List bytes) {
    if (bytes.length < 6) return false;
    return bytes[0] == 0x47 && // 'G'
        bytes[1] == 0x49 && // 'I'
        bytes[2] == 0x46 && // 'F'
        bytes[3] == 0x38 && // '8'
        (bytes[4] == 0x37 || bytes[4] == 0x39) && // '7' or '9'
        bytes[5] == 0x61; // 'a'
  }

  static bool isSupportedImageBytes(Uint8List bytes, {String? contentType}) {
    final ct = (contentType ?? '').toLowerCase();
    if (ct.contains('text/html') ||
        ct.contains('text/plain') ||
        ct.contains('application/json') ||
        ct.contains('application/xml') ||
        ct.contains('text/xml') ||
        ct.contains('javascript')) {
      return false;
    }
    if (bytes.length < 4) return false;
    // JPEG: FF D8 FF
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
      return true;
    }
    // PNG: 89 50 4E 47 0D 0A 1A 0A
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return true;
    }
    // GIF: GIF87a / GIF89a
    if (isGifBytes(bytes)) {
      return true;
    }
    // WebP: RIFF....WEBP
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    // BMP: BM
    if (bytes[0] == 0x42 && bytes[1] == 0x4D) {
      return true;
    }
    // AVIF/HEIF (ISO BMFF): ....ftyp
    if (bytes.length >= 12 &&
        bytes[4] == 0x66 &&
        bytes[5] == 0x74 &&
        bytes[6] == 0x79 &&
        bytes[7] == 0x70) {
      return true;
    }
    // ICO: 00 00 01 00
    if (bytes[0] == 0x00 &&
        bytes[1] == 0x00 &&
        bytes[2] == 0x01 &&
        bytes[3] == 0x00) {
      return true;
    }
    return false;
  }

  static int getNum(int scrambleId, int aid, String filenameWithoutExt) {
    if (aid < scrambleId) return 0;
    if (aid < scramble268850) return 10;
    final x = aid < scramble421926 ? 10 : 8;
    final digest = JmCrypto.md5Hex('$aid$filenameWithoutExt');
    final lastCode = digest.codeUnitAt(digest.length - 1);
    return (lastCode % x) * 2 + 2;
  }

  static int getNumByUrl(int scrambleId, String url) {
    if (isGifUrl(url)) return 0;
    final cleanUrl = url.split('?').first.split('#').first;
    final match = RegExp(r'/media/photos/(\d+)/([^/]+)$').firstMatch(cleanUrl);
    if (match == null) return 0;
    final aid = int.tryParse(match.group(1) ?? '') ?? 0;
    final file = match.group(2) ?? '';
    final dotIdx = file.lastIndexOf('.');
    final baseName = dotIdx > 0 ? file.substring(0, dotIdx) : file;
    return getNum(scrambleId, aid, baseName);
  }

  static Uint8List decodeStripsSync(
    Uint8List rawBytes,
    int num, {
    bool fastBmp = false,
  }) {
    if (num <= 0 || isGifBytes(rawBytes)) return rawBytes;
    final src = img.decodeImage(rawBytes);
    if (src == null || src.numFrames > 1) return rawBytes;

    final w = src.width;
    final h = src.height;
    if (w <= 0 || h < num) return rawBytes;
    final over = h % num;
    final baseMove = h ~/ num;

    final canFastCopy = !src.hasPalette &&
        src.format == img.Format.uint8 &&
        (src.numChannels == 3 || src.numChannels == 4) &&
        src.data != null;

    final img.Image dst;
    final srcData = canFastCopy ? src.data! : null;
    final srcBytes = srcData?.toUint8List();
    final rowBytes = w * src.numChannels;
    final srcStride = srcData?.rowStride ?? 0;

    if (canFastCopy && srcBytes != null && srcBytes.lengthInBytes >= h * srcStride && srcStride >= rowBytes) {
      dst = img.Image(
        width: w,
        height: h,
        numChannels: src.numChannels,
        format: img.Format.uint8,
      );
      final dstData = dst.data!;
      final dstBytes = dstData.toUint8List();
      final dstStride = dstData.rowStride;

      if (srcStride == rowBytes && dstStride == rowBytes) {
        for (var i = 0; i < num; i++) {
          final ySrc = h - (baseMove * (i + 1)) - over;
          final yDst = baseMove * i + (i == 0 ? 0 : over);
          final sliceH = i == 0 ? baseMove + over : baseMove;
          final srcOff = ySrc * rowBytes;
          final dstOff = yDst * rowBytes;
          final len = sliceH * rowBytes;
          dstBytes.setRange(dstOff, dstOff + len, srcBytes, srcOff);
        }
      } else {
        for (var i = 0; i < num; i++) {
          final ySrc = h - (baseMove * (i + 1)) - over;
          final yDst = baseMove * i + (i == 0 ? 0 : over);
          final sliceH = i == 0 ? baseMove + over : baseMove;
          for (var r = 0; r < sliceH; r++) {
            final srcOff = (ySrc + r) * srcStride;
            final dstOff = (yDst + r) * dstStride;
            dstBytes.setRange(dstOff, dstOff + rowBytes, srcBytes, srcOff);
          }
        }
      }
    } else {
      dst = img.Image(width: w, height: h);
      for (var i = 0; i < num; i++) {
        final ySrc = h - (baseMove * (i + 1)) - over;
        final yDst = baseMove * i + (i == 0 ? 0 : over);
        final sliceH = i == 0 ? baseMove + over : baseMove;
        final cropped = img.copyCrop(src, x: 0, y: ySrc, width: w, height: sliceH);
        img.compositeImage(dst, cropped, dstX: 0, dstY: yDst);
      }
    }

    if (fastBmp) {
      return Uint8List.fromList(img.encodeBmp(dst));
    }
    return Uint8List.fromList(img.encodeJpg(dst, quality: 90));
  }

  /// Uses native Flutter Skia (C++/NEON) to decode WebP/JPEG and rearrange strips,
  /// then hands raw RGBA bytes to the persistent [BackgroundWorkerPool] for JPEG encoding.
  /// Returns `null` when Skia is unavailable or image exceeds safe readback bounds.
  static Future<Uint8List?> _tryDecodeStripsWithSkia(
    Uint8List rawBytes,
    int num,
  ) async {
    try {
      // Only run when Flutter's engine binding is active (skip in headless pure-Dart tests).
      WidgetsBinding.instance;
    } catch (_) {
      return null;
    }

    final decoded = await _skiaOfflineGate.run<({Uint8List? rgba, int w, int h, bool passthrough})?>(() async {
      ui.Codec? codec;
      ui.Image? srcImage;
      ui.Picture? picture;
      ui.Image? outImage;
      try {
        final buffer = await ui.ImmutableBuffer.fromUint8List(rawBytes);
        // instantiateImageCodecFromBuffer takes ownership of buffer and disposes it internally.
        codec = await ui.instantiateImageCodecFromBuffer(buffer);

        if (codec.frameCount > 1) {
          return (rgba: null, w: 0, h: 0, passthrough: true);
        }

        final frame = await codec.getNextFrame();
        srcImage = frame.image;
        final w = srcImage.width;
        final h = srcImage.height;
        if (w <= 0 || h < num) {
          return (rgba: null, w: 0, h: 0, passthrough: true);
        }
        // Guard against extreme mega-strips causing large RGBA readback spikes on mobile.
        if (w * h > _maxSkiaReadbackPixels || w > 8192 || h > 8192) {
          return null;
        }

        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(
          recorder,
          ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        );
        final paint = ui.Paint()
          ..isAntiAlias = false
          ..filterQuality = ui.FilterQuality.none;

        final over = h % num;
        final baseMove = h ~/ num;
        final srcW = w.toDouble();

        for (var i = 0; i < num; i++) {
          final ySrc = h - (baseMove * (i + 1)) - over;
          final yDst = baseMove * i + (i == 0 ? 0 : over);
          final sliceH = i == 0 ? baseMove + over : baseMove;
          canvas.drawImageRect(
            srcImage,
            ui.Rect.fromLTWH(0, ySrc.toDouble(), srcW, sliceH.toDouble()),
            ui.Rect.fromLTWH(0, yDst.toDouble(), srcW, sliceH.toDouble()),
            paint,
          );
        }

        picture = recorder.endRecording();
        outImage = await picture.toImage(w, h);
        // Release source image and picture immediately before RGBA readback.
        picture.dispose();
        picture = null;
        srcImage.dispose();
        srcImage = null;

        final byteData = await outImage.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (byteData == null) return null;
        final rgba = byteData.buffer.asUint8List(
          byteData.offsetInBytes,
          byteData.lengthInBytes,
        );
        return (rgba: rgba, w: w, h: h, passthrough: false);
      } catch (_) {
        return null;
      } finally {
        outImage?.dispose();
        picture?.dispose();
        srcImage?.dispose();
        codec?.dispose();
      }
    });

    if (decoded == null) return null;
    if (decoded.passthrough) return rawBytes;
    final rgba = decoded.rgba;
    if (rgba == null || rgba.isEmpty) return null;

    final outTransfer = await BackgroundWorkerPool.instance.run<_RgbaEncodeArgs, TransferableTypedData>(
      _encodeRgbaJpegWorkerEntry,
      _RgbaEncodeArgs(
        TransferableTypedData.fromList(<Uint8List>[rgba]),
        decoded.w,
        decoded.h,
        90,
      ),
    );
    return outTransfer.materialize().asUint8List();
  }

  static bool isWebPOrAvifBytes(Uint8List bytes) {
    if (bytes.length < 12) return false;
    // WebP: RIFF....WEBP
    if (bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    // AVIF/HEIF: ....ftyp
    if (bytes[4] == 0x66 &&
        bytes[5] == 0x74 &&
        bytes[6] == 0x79 &&
        bytes[7] == 0x70) {
      return true;
    }
    return false;
  }

  static Future<Uint8List> decodeStrips(
    Uint8List rawBytes,
    int num, {
    bool fastBmp = false,
  }) async {
    if (num <= 0 || isGifBytes(rawBytes)) return rawBytes;

    // Native Skia decode avoids slow pure-Dart WebP/AVIF decoding; for JPEG/PNG,
    // pure-Dart decode inside the persistent WorkerPool avoids RGBA readback overhead.
    if (!fastBmp && isWebPOrAvifBytes(rawBytes)) {
      try {
        final skiaResult = await _tryDecodeStripsWithSkia(rawBytes, num);
        if (skiaResult != null) return skiaResult;
      } catch (_) {
        // Fallback to pure-Dart worker pool below.
      }
    }

    final outTransfer = await BackgroundWorkerPool.instance.run<_StripWorkerArgs, TransferableTypedData>(
      _decodeStripsWorkerEntry,
      _StripWorkerArgs(
        TransferableTypedData.fromList(<Uint8List>[rawBytes]),
        num,
        fastBmp,
      ),
    );
    return outTransfer.materialize().asUint8List();
  }
}
