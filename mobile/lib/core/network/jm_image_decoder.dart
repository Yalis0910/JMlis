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
    final dst = img.Image(width: w, height: h);
    final over = h % num;

    for (var i = 0; i < num; i++) {
      final baseMove = h ~/ num;
      final ySrc = h - (baseMove * (i + 1)) - over;
      final yDst = baseMove * i + (i == 0 ? 0 : over);
      final sliceH = i == 0 ? baseMove + over : baseMove;

      final cropped = img.copyCrop(src, x: 0, y: ySrc, width: w, height: sliceH);
      img.compositeImage(dst, cropped, dstX: 0, dstY: yDst);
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
