import 'dart:async';
import 'dart:collection';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'jm_crypto.dart';

class _DecodeGate {
  final int maxConcurrent;
  int _active = 0;
  final Queue<Completer<void>> _waiters = Queue();

  _DecodeGate(this.maxConcurrent);

  Future<T> run<T>(Future<T> Function() task) async {
    if (_active >= maxConcurrent) {
      final c = Completer<void>();
      _waiters.add(c);
      await c.future;
    }
    _active++;
    try {
      return await task();
    } finally {
      _active--;
      if (_waiters.isNotEmpty) {
        _waiters.removeFirst().complete();
      }
    }
  }
}

class JmImageDecoder {
  static const int scramble268850 = 268850;
  static const int scramble421926 = 421926;
  static final _DecodeGate _isolateGate = _DecodeGate(3);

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
    return Uint8List.fromList(img.encodeJpg(dst, quality: 92));
  }

  static Future<Uint8List> decodeStrips(
    Uint8List rawBytes,
    int num, {
    bool fastBmp = false,
  }) {
    if (num <= 0 || isGifBytes(rawBytes)) return Future.value(rawBytes);
    return _isolateGate.run(
      () => Isolate.run(() => decodeStripsSync(rawBytes, num, fastBmp: fastBmp)),
    );
  }
}
