import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jmlis/core/network/jm_image_decoder.dart';

void main() {
  test('getNumByUrl matches JMComic segmentation rules and skips GIFs', () {
    expect(JmImageDecoder.getNum(220980, 200000, '00001'), 0);
    expect(JmImageDecoder.getNum(220980, 250000, '00001'), 10);
    final n = JmImageDecoder.getNumByUrl(
      220980,
      'https://cdn-msp.jmapiproxy1.cc/media/photos/498976/00001.webp?v=1',
    );
    expect(n >= 2 && n % 2 == 0, isTrue);

    expect(
      JmImageDecoder.getNumByUrl(
        220980,
        'https://cdn-msp2.jmapiproxy2.cc/media/photos/279111/00001.gif',
      ),
      0,
    );
    expect(
      JmImageDecoder.getNumByUrl(
        220980,
        'https://cdn-msp2.jmapiproxy2.cc/media/photos/279111/00002.GIF?v=123#frag',
      ),
      0,
    );
  });

  test('decodeStrips preserves GIF and multi-frame animated images untouched', () async {
    final frame1 = img.Image(width: 12, height: 24)..clear(img.ColorRgb8(255, 0, 0));
    final frame2 = img.Image(width: 12, height: 24)..clear(img.ColorRgb8(0, 255, 0));
    frame1.addFrame(frame2);
    final gifBytes = Uint8List.fromList(img.encodeGif(frame1));

    expect(JmImageDecoder.isGifBytes(gifBytes), isTrue);
    expect(JmImageDecoder.decodeStripsSync(gifBytes, 12), equals(gifBytes));
    expect(await JmImageDecoder.decodeStrips(gifBytes, 12, fastBmp: true), equals(gifBytes));

    final animPng = Uint8List.fromList(img.encodePng(frame1));
    expect(JmImageDecoder.isGifBytes(animPng), isFalse);
    expect(JmImageDecoder.decodeStripsSync(animPng, 12), equals(animPng));
  });

  test('decodeStripsSync restores vertical strip order', () {
    const w = 20;
    const h = 62;
    const num = 6;
    final orig = img.Image(width: w, height: h);
    for (var y = 0; y < h; y++) {
      final c = y < h ~/ 2 ? img.ColorRgb8(255, 0, 0) : img.ColorRgb8(0, 0, 255);
      for (var x = 0; x < w; x++) {
        orig.setPixel(x, y, c);
      }
    }

    final scrambled = img.Image(width: w, height: h);
    final over = h % num;
    for (var i = 0; i < num; i++) {
      final baseMove = h ~/ num;
      final ySrc = baseMove * i + (i == 0 ? 0 : over);
      final yDst = h - (baseMove * (i + 1)) - over;
      final sliceH = i == 0 ? baseMove + over : baseMove;
      final crop = img.copyCrop(orig, x: 0, y: ySrc, width: w, height: sliceH);
      img.compositeImage(scrambled, crop, dstX: 0, dstY: yDst);
    }

    final restoredBytes = JmImageDecoder.decodeStripsSync(
      Uint8List.fromList(img.encodePng(scrambled)),
      num,
    );
    final restored = img.decodeImage(restoredBytes)!;
    final top = restored.getPixel(10, 4);
    final bottom = restored.getPixel(10, h - 4);
    expect(top.r > 200 && top.b < 60, isTrue);
    expect(bottom.b > 200 && bottom.r < 60, isTrue);

    final bmpBytes = JmImageDecoder.decodeStripsSync(
      Uint8List.fromList(img.encodePng(scrambled)),
      num,
      fastBmp: true,
    );
    expect(bmpBytes.length >= 2 && bmpBytes[0] == 0x42 && bmpBytes[1] == 0x4D, isTrue);
    final restoredBmp = img.decodeImage(bmpBytes)!;
    expect(restoredBmp.getPixel(10, 4).r > 200, isTrue);
  });

  test('decodeStripsSync row-copy matches reference algorithm for RGBA odd height', () {
    const w = 17;
    const h = 73; // odd height not divisible by num=6
    const num = 6;
    final orig = img.Image(width: w, height: h, numChannels: 4, format: img.Format.uint8);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        orig.setPixelRgba(x, y, (x * 13) % 256, (y * 3) % 256, ((x + y) * 5) % 256, 255);
      }
    }

    final scrambled = img.Image(width: w, height: h, numChannels: 4, format: img.Format.uint8);
    final over = h % num;
    final baseMove = h ~/ num;
    for (var i = 0; i < num; i++) {
      final ySrc = baseMove * i + (i == 0 ? 0 : over);
      final yDst = h - (baseMove * (i + 1)) - over;
      final sliceH = i == 0 ? baseMove + over : baseMove;
      final crop = img.copyCrop(orig, x: 0, y: ySrc, width: w, height: sliceH);
      img.compositeImage(scrambled, crop, dstX: 0, dstY: yDst);
    }

    final restoredBmpBytes = JmImageDecoder.decodeStripsSync(
      Uint8List.fromList(img.encodePng(scrambled)),
      num,
      fastBmp: true,
    );
    final restored = img.decodeImage(restoredBmpBytes)!;
    expect(restored.width, w);
    expect(restored.height, h);
    for (var y = 0; y < h; y += 5) {
      for (var x = 0; x < w; x += 4) {
        final pOrig = orig.getPixel(x, y);
        final pRest = restored.getPixel(x, y);
        expect(pRest.r, pOrig.r);
        expect(pRest.g, pOrig.g);
        expect(pRest.b, pOrig.b);
      }
    }
  });

  group('isSupportedImageBytes', () {
    test('accepts JPEG, PNG, GIF, WebP, BMP, AVIF/HEIF, and ICO headers', () {
      expect(
        JmImageDecoder.isSupportedImageBytes(
          Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]),
          contentType: 'image/jpeg',
        ),
        isTrue,
      );
      expect(
        JmImageDecoder.isSupportedImageBytes(
          Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
          contentType: 'image/png',
        ),
        isTrue,
      );
      expect(
        JmImageDecoder.isSupportedImageBytes(
          Uint8List.fromList('GIF89a'.codeUnits),
          contentType: 'image/gif',
        ),
        isTrue,
      );
      expect(
        JmImageDecoder.isSupportedImageBytes(
          Uint8List.fromList('RIFF\x00\x00\x00\x00WEBP'.codeUnits),
          contentType: 'image/webp',
        ),
        isTrue,
      );
      expect(
        JmImageDecoder.isSupportedImageBytes(
          Uint8List.fromList([0x42, 0x4D, 0x00, 0x00]),
        ),
        isTrue,
      );
      expect(
        JmImageDecoder.isSupportedImageBytes(
          Uint8List.fromList([
            0x00, 0x00, 0x00, 0x18,
            0x66, 0x74, 0x79, 0x70,
            0x61, 0x76, 0x69, 0x66,
          ]),
          contentType: 'image/avif',
        ),
        isTrue,
      );
      expect(
        JmImageDecoder.isSupportedImageBytes(
          Uint8List.fromList([0x00, 0x00, 0x01, 0x00]),
        ),
        isTrue,
      );
    });

    test('rejects HTML, disallowed content types, and truncated garbage', () {
      expect(
        JmImageDecoder.isSupportedImageBytes(
          Uint8List.fromList('<html>blocked</html>'.codeUnits),
        ),
        isFalse,
      );
      expect(
        JmImageDecoder.isSupportedImageBytes(
          Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]),
          contentType: 'text/html; charset=utf-8',
        ),
        isFalse,
      );
      expect(
        JmImageDecoder.isSupportedImageBytes(
          Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]),
          contentType: 'application/json',
        ),
        isFalse,
      );
      expect(
        JmImageDecoder.isSupportedImageBytes(
          Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]),
          contentType: 'text/plain',
        ),
        isFalse,
      );
      expect(
        JmImageDecoder.isSupportedImageBytes(
          Uint8List.fromList([0xFF, 0xD8, 0xFF]),
        ),
        isFalse,
      );
      expect(
        JmImageDecoder.isSupportedImageBytes(
          Uint8List.fromList([0x01, 0x02, 0x03, 0x04]),
          contentType: 'application/octet-stream',
        ),
        isFalse,
      );
    });
  });
}
