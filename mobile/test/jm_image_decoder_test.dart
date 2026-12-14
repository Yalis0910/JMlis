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
}
