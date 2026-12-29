import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../platform/platform_capabilities.dart';
import 'jm_image_decoder.dart';

/// Pure geometry record for a single JM horizontal strip blit.
class JmStripSlice {
  final int ySrc;
  final int yDst;
  final int sliceHeight;

  const JmStripSlice({
    required this.ySrc,
    required this.yDst,
    required this.sliceHeight,
  });
}

/// Computes the ordered list of strip source/destination vertical ranges for a
/// scrambled image of height [height] split into [scrambleNum] strips.
List<JmStripSlice> computeJmStripSlices(int height, int scrambleNum) {
  if (scrambleNum <= 0 || height < scrambleNum) return const [];
  final over = height % scrambleNum;
  final baseMove = height ~/ scrambleNum;
  return List<JmStripSlice>.generate(scrambleNum, (i) {
    final ySrc = height - (baseMove * (i + 1)) - over;
    final yDst = baseMove * i + (i == 0 ? 0 : over);
    final sliceHeight = i == 0 ? baseMove + over : baseMove;
    return JmStripSlice(ySrc: ySrc, yDst: yDst, sliceHeight: sliceHeight);
  }, growable: false);
}

/// Resolves safe output dimensions for offscreen Skia unscrambling while
/// respecting GPU maximum texture bounds (prevents Android black screens / CPU fallback).
({int width, int height}) resolveUnscrambledTargetSize({
  required int srcWidth,
  required int srcHeight,
  int? targetWidth,
  int maxTextureExtent = 8192,
}) {
  if (srcWidth <= 0 || srcHeight <= 0) {
    return (width: math.max(1, srcWidth), height: math.max(1, srcHeight));
  }
  var outW = (targetWidth != null && targetWidth > 0 && targetWidth < srcWidth)
      ? targetWidth
      : srcWidth;
  var scale = outW / srcWidth;
  var outH = math.max(1, (srcHeight * scale).round());
  if (maxTextureExtent > 0 && outH > maxTextureExtent) {
    scale = maxTextureExtent / srcHeight;
    outW = math.max(1, (srcWidth * scale).round());
    outH = maxTextureExtent;
  }
  if (maxTextureExtent > 0 && outW > maxTextureExtent) {
    scale = maxTextureExtent / srcWidth;
    outW = maxTextureExtent;
    outH = math.max(1, (srcHeight * scale).round());
  }
  return (width: outW, height: outH);
}

/// Decides whether a scrambled image should use zero-copy GPU direct-blit
/// (skipping offscreen `picture.toImage` render target allocation).
bool isEligibleForDirectStripBlit({
  required int srcWidth,
  required int srcHeight,
  required int scrambleNum,
  int? targetWidth,
  int maxDirectHeight = 4096,
}) {
  if (scrambleNum <= 0 || srcWidth <= 0 || srcHeight < scrambleNum) {
    return false;
  }
  if (srcHeight > maxDirectHeight) {
    return false;
  }
  if (targetWidth != null && targetWidth > 0 && srcWidth > (targetWidth * 1.35).round()) {
    return false;
  }
  return true;
}

class _RasterGate {
  final int maxConcurrent;
  int _active = 0;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  _RasterGate(this.maxConcurrent);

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

/// Probes encoded image dimensions via `ui.ImageDescriptor.encoded` (< 0.1ms, no pixel decode)
/// to pick the optimal provider: zero-copy direct GPU blit for normal-sized scrambled pages,
/// or raster-gated downscaled Skia unscrambling for oversized / ultra-tall strips.
Future<ImageProvider> createOptimalJmImageProvider({
  required String cacheKey,
  Uint8List? bytes,
  String? filePath,
  required int scrambleNum,
  int? targetWidth,
  double scale = 1.0,
}) async {
  if (scrambleNum <= 0) {
    return JmUnscrambledImageProvider(
      cacheKey: cacheKey,
      bytes: bytes,
      filePath: filePath,
      scrambleNum: 0,
      targetWidth: targetWidth,
      scale: scale,
    );
  }

  if (bytes != null && bytes.isNotEmpty && JmImageDecoder.isGifBytes(bytes)) {
    return JmUnscrambledImageProvider(
      cacheKey: cacheKey,
      bytes: bytes,
      filePath: filePath,
      scrambleNum: 0,
      targetWidth: targetWidth,
      scale: scale,
    );
  }

  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  try {
    if (bytes != null && bytes.isNotEmpty) {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    } else if (filePath != null && filePath.isNotEmpty) {
      buffer = await ui.ImmutableBuffer.fromFilePath(filePath);
    }
    if (buffer != null) {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final directOk = isEligibleForDirectStripBlit(
        srcWidth: descriptor.width,
        srcHeight: descriptor.height,
        scrambleNum: scrambleNum,
        targetWidth: targetWidth,
      );
      if (directOk) {
        return JmDirectScrambledImageProvider(
          cacheKey: cacheKey,
          bytes: bytes,
          filePath: filePath,
          scrambleNum: scrambleNum,
          scale: scale,
        );
      }
    }
  } catch (_) {
    // Fallback to standard JmUnscrambledImageProvider if header probe fails.
  } finally {
    descriptor?.dispose();
    buffer?.dispose();
  }

  return JmUnscrambledImageProvider(
    cacheKey: cacheKey,
    bytes: bytes,
    filePath: filePath,
    scrambleNum: scrambleNum,
    targetWidth: targetWidth,
    scale: scale,
  );
}

/// Zero-copy GPU direct-blit provider: decodes only the scrambled source texture once
/// (zero `PictureRecorder`, zero offscreen `picture.toImage`, half peak VRAM).
/// Must be rendered via [JmDirectScrambledImage] which blits the strips directly on paint.
class JmDirectScrambledImageProvider
    extends ImageProvider<JmDirectScrambledImageProvider> {
  final String cacheKey;
  final Uint8List? bytes;
  final String? filePath;
  final int scrambleNum;
  final double scale;

  bool _isAnimated = false;

  JmDirectScrambledImageProvider({
    required this.cacheKey,
    this.bytes,
    this.filePath,
    required this.scrambleNum,
    this.scale = 1.0,
  }) : assert(bytes != null || filePath != null, 'Either bytes or filePath must be provided');

  /// True when the decoded codec turned out to be multi-frame animated (GIF / animated WebP).
  bool get isAnimated => _isAnimated;

  @override
  Future<JmDirectScrambledImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<JmDirectScrambledImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    JmDirectScrambledImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadDirectCodec(key),
      scale: key.scale,
      debugLabel: 'direct:${key.cacheKey}',
    );
  }

  Future<ui.Codec> _loadDirectCodec(JmDirectScrambledImageProvider key) async {
    final ui.ImmutableBuffer buffer;
    final mem = key.bytes;
    if (mem != null && mem.isNotEmpty) {
      if (JmImageDecoder.isGifBytes(mem)) {
        key._isAnimated = true;
      }
      buffer = await ui.ImmutableBuffer.fromUint8List(mem);
    } else {
      final path = key.filePath;
      if (path == null || path.isEmpty) {
        throw StateError('Missing image source for ${key.cacheKey}');
      }
      buffer = await ui.ImmutableBuffer.fromFilePath(path);
    }
    // instantiateImageCodecFromBuffer takes ownership of buffer and disposes it internally.
    final codec = await ui.instantiateImageCodecFromBuffer(buffer);
    if (codec.frameCount > 1) {
      key._isAnimated = true;
    }
    return codec;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is JmDirectScrambledImageProvider &&
        other.cacheKey == cacheKey &&
        other.scrambleNum == scrambleNum &&
        other.scale == scale;
  }

  @override
  int get hashCode => Object.hash('direct', cacheKey, scrambleNum, scale);

  @override
  String toString() =>
      'JmDirectScrambledImageProvider($cacheKey, scramble=$scrambleNum, scale=$scale)';
}

/// Renders a [JmDirectScrambledImageProvider] by blitting horizontal strips directly
/// from the cached `ui.Image` onto the active Canvas without any offscreen render pass.
/// Strictly pairs `ImageStream` listeners and `ImageInfo.dispose()` to prevent texture leaks.
class JmDirectScrambledImage extends StatefulWidget {
  final JmDirectScrambledImageProvider provider;
  final BoxFit fit;
  final double? width;
  final Widget Function(BuildContext context)? loadingBuilder;
  final Widget Function(BuildContext context, Object error, StackTrace? stack)? errorBuilder;
  final ValueChanged<double>? onAspectRatio;

  const JmDirectScrambledImage({
    super.key,
    required this.provider,
    this.fit = BoxFit.fitWidth,
    this.width,
    this.loadingBuilder,
    this.errorBuilder,
    this.onAspectRatio,
  });

  @override
  State<JmDirectScrambledImage> createState() => _JmDirectScrambledImageState();
}

class _JmDirectScrambledImageState extends State<JmDirectScrambledImage> {
  ImageStream? _imageStream;
  ImageStreamListener? _listener;
  ImageInfo? _imageInfo;
  Object? _lastError;
  StackTrace? _lastStack;
  bool _reportedAspect = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolveStream();
  }

  @override
  void didUpdateWidget(covariant JmDirectScrambledImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.provider != widget.provider) {
      _reportedAspect = false;
      _resolveStream();
    }
  }

  void _resolveStream() {
    final newStream = widget.provider.resolve(createLocalImageConfiguration(context));
    if (newStream.key == _imageStream?.key) return;
    _stopListening();
    _imageStream = newStream;
    _lastError = null;
    _lastStack = null;
    _listener = ImageStreamListener(
      _handleImageFrame,
      onError: _handleImageError,
    );
    newStream.addListener(_listener!);
  }

  void _handleImageFrame(ImageInfo info, bool synchronousCall) {
    if (!mounted) {
      info.dispose();
      return;
    }
    final oldInfo = _imageInfo;
    _imageInfo = info;
    _lastError = null;
    _lastStack = null;
    oldInfo?.dispose();

    if (!_reportedAspect && widget.onAspectRatio != null) {
      final w = info.image.width;
      final h = info.image.height;
      if (w > 0 && h > 0) {
        _reportedAspect = true;
        widget.onAspectRatio?.call(w / h);
      }
    }

    if (mounted) {
      setState(() {});
    }
  }

  void _handleImageError(Object error, StackTrace? stack) {
    if (!mounted) return;
    setState(() {
      _lastError = error;
      _lastStack = stack;
    });
  }

  void _stopListening() {
    if (_imageStream != null && _listener != null) {
      _imageStream!.removeListener(_listener!);
    }
    _imageStream = null;
    _listener = null;
  }

  @override
  void dispose() {
    _stopListening();
    _imageInfo?.dispose();
    _imageInfo = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_lastError != null && _imageInfo == null) {
      if (widget.errorBuilder != null) {
        return widget.errorBuilder!(context, _lastError!, _lastStack);
      }
      return const SizedBox.shrink();
    }
    final info = _imageInfo;
    if (info == null) {
      if (widget.loadingBuilder != null) {
        return widget.loadingBuilder!(context);
      }
      return const SizedBox.shrink();
    }

    final img = info.image;
    final scrambleNum = widget.provider.isAnimated ? 0 : widget.provider.scrambleNum;
    final paintWidget = CustomPaint(
      isComplex: true,
      willChange: false,
      painter: _JmDirectStripPainter(
        image: img,
        scrambleNum: scrambleNum,
        fit: widget.fit,
      ),
    );

    if (widget.fit == BoxFit.fitWidth && img.width > 0 && img.height > 0) {
      return SizedBox(
        width: widget.width ?? double.infinity,
        child: AspectRatio(
          aspectRatio: img.width / img.height,
          child: paintWidget,
        ),
      );
    }

    return SizedBox.expand(
      child: widget.fit == BoxFit.cover
          ? ClipRect(child: paintWidget)
          : paintWidget,
    );
  }
}

class _JmDirectStripPainter extends CustomPainter {
  final ui.Image image;
  final int scrambleNum;
  final BoxFit fit;

  const _JmDirectStripPainter({
    required this.image,
    required this.scrambleNum,
    required this.fit,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final w = image.width;
    final h = image.height;
    if (w <= 0 || h <= 0) return;

    final srcSize = Size(w.toDouble(), h.toDouble());
    final fitted = applyBoxFit(fit, srcSize, size);
    final dstRect = Alignment.center.inscribe(fitted.destination, Offset.zero & size);

    final isExact1x = (dstRect.width - w).abs() < 0.5 && (dstRect.height - h).abs() < 0.5;
    final paint = ui.Paint()
      ..isAntiAlias = false
      ..filterQuality = isExact1x ? ui.FilterQuality.none : ui.FilterQuality.medium;

    if (scrambleNum <= 0 || h < scrambleNum) {
      final srcRect = Alignment.center.inscribe(fitted.source, Offset.zero & srcSize);
      canvas.drawImageRect(image, srcRect, dstRect, paint);
      return;
    }

    // For BoxFit.cover, compute full scaled rect so strips align cleanly, then clip to viewport.
    final Rect fullDstRect;
    final bool needsClip;
    if (fit == BoxFit.cover) {
      final scale = math.max(size.width / w, size.height / h);
      final scaledW = w * scale;
      final scaledH = h * scale;
      fullDstRect = Rect.fromLTWH(
        (size.width - scaledW) * 0.5,
        (size.height - scaledH) * 0.5,
        scaledW,
        scaledH,
      );
      needsClip = true;
    } else {
      fullDstRect = dstRect;
      needsClip = false;
    }

    if (needsClip) {
      canvas.save();
      canvas.clipRect(Offset.zero & size);
    }

    final slices = computeJmStripSlices(h, scrambleNum);
    final srcW = w.toDouble();
    final scaleY = fullDstRect.height / h;

    // Share exact edge coordinates between consecutive strips so fractional DPI never shows 1px seams.
    var prevBottom = fullDstRect.top;
    for (var i = 0; i < slices.length; i++) {
      final s = slices[i];
      final dstTop = prevBottom;
      final dstBottom = (i == slices.length - 1)
          ? fullDstRect.bottom
          : fullDstRect.top + (s.yDst + s.sliceHeight) * scaleY;
      prevBottom = dstBottom;
      if (dstBottom <= dstTop) continue;

      canvas.drawImageRect(
        image,
        ui.Rect.fromLTWH(0, s.ySrc.toDouble(), srcW, s.sliceHeight.toDouble()),
        ui.Rect.fromLTRB(fullDstRect.left, dstTop, fullDstRect.right, dstBottom),
        paint,
      );
    }

    if (needsClip) {
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _JmDirectStripPainter oldDelegate) =>
      !identical(oldDelegate.image, image) ||
      oldDelegate.scrambleNum != scrambleNum ||
      oldDelegate.fit != fit;
}

/// 基于 Flutter 原生 Skia (C++/NEON) 的条带反混淆 ImageProvider：
/// - 零纯 Dart `package:image` 解码
/// - 零 BMP/JPEG 二次重编码
/// - 使用 `ImmutableBuffer` 零拷贝送解码，并受光栅闸门限流防掉帧
/// - 自动保护 GPU 最大纹理高度（8192px），避免超长条漫黑屏或软件回退
/// - GIF 与多帧动图 WebP/APNG 自动原样透传
class JmUnscrambledImageProvider extends ImageProvider<JmUnscrambledImageProvider> {
  static final _RasterGate _rasterGate = _RasterGate(isDesktopPlatform ? 2 : 1);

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

  Future<ui.ImmutableBuffer> _openBuffer(JmUnscrambledImageProvider key) async {
    final mem = key.bytes;
    if (mem != null && mem.isNotEmpty) {
      return ui.ImmutableBuffer.fromUint8List(mem);
    }
    final path = key.filePath;
    if (path == null || path.isEmpty) {
      throw StateError('Missing image source for ${key.cacheKey}');
    }
    return ui.ImmutableBuffer.fromFilePath(path);
  }

  Future<bool> _isGifSource(JmUnscrambledImageProvider key) async {
    final mem = key.bytes;
    if (mem != null && mem.isNotEmpty) {
      return JmImageDecoder.isGifBytes(mem);
    }
    final path = key.filePath;
    if (path == null || path.isEmpty) return false;
    final raf = await File(path).open();
    try {
      final header = await raf.read(6);
      return JmImageDecoder.isGifBytes(header);
    } finally {
      await raf.close();
    }
  }

  Future<ui.Codec> _loadPassthroughCodec(JmUnscrambledImageProvider key) async {
    final isGif = await _isGifSource(key);
    final buffer = await _openBuffer(key);
    // instantiateImageCodecFromBuffer / instantiateImageCodecWithSize own and dispose buffer.
    if (isGif) {
      return ui.instantiateImageCodecFromBuffer(buffer);
    }
    final tw = key.targetWidth;
    if (tw != null && tw > 0) {
      return ui.instantiateImageCodecWithSize(
        buffer,
        getTargetSize: (int intrinsicW, int intrinsicH) {
          final resolved = resolveUnscrambledTargetSize(
            srcWidth: intrinsicW,
            srcHeight: intrinsicH,
            targetWidth: tw,
          );
          return ui.TargetImageSize(width: resolved.width, height: resolved.height);
        },
      );
    }
    return ui.instantiateImageCodecFromBuffer(buffer);
  }

  Future<ui.Codec> _loadUnscrambledCodec(JmUnscrambledImageProvider key) async {
    final isGif = await _isGifSource(key);
    final buffer = await _openBuffer(key);
    // instantiateImageCodecFromBuffer takes ownership of buffer and disposes it internally.
    final codec = await ui.instantiateImageCodecFromBuffer(buffer);

    if (isGif || codec.frameCount > 1) {
      // 多帧动图（GIF / 动态 WebP / APNG）原样交回引擎播放，不做条带重排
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

      final target = resolveUnscrambledTargetSize(
        srcWidth: w,
        srcHeight: h,
        targetWidth: key.targetWidth,
      );
      final outW = target.width;
      final outH = target.height;
      final scaleY = outH / h;

      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(
        recorder,
        ui.Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
      );
      final paint = ui.Paint()
        ..isAntiAlias = false
        ..filterQuality = (outW == w && outH == h)
            ? ui.FilterQuality.none
            : ui.FilterQuality.medium;

      final slices = computeJmStripSlices(h, num);
      final srcW = w.toDouble();
      final dstW = outW.toDouble();

      for (var i = 0; i < slices.length; i++) {
        final s = slices[i];
        // 相邻条带共享同一整数舍入边界，避免缩放后出现 1px 接缝
        final dstTop = (s.yDst * scaleY).round().toDouble();
        final dstBottom = (i == slices.length - 1)
            ? outH.toDouble()
            : ((s.yDst + s.sliceHeight) * scaleY).round().toDouble();
        if (dstBottom <= dstTop) continue;

        canvas.drawImageRect(
          srcImage,
          ui.Rect.fromLTWH(0, s.ySrc.toDouble(), srcW, s.sliceHeight.toDouble()),
          ui.Rect.fromLTRB(0, dstTop, dstW, dstBottom),
          paint,
        );
      }

      picture = recorder.endRecording();
      final recorded = picture;
      // 限制并发离屏光栅化，防止快速滑屏时抢占 Flutter Raster/GPU 线程造成掉帧
      final outImage = await _rasterGate.run(() => recorded.toImage(outW, outH));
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
