import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../core/network/pairing_uri.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/liquid_glass.dart';

/// Full-screen QR code scanner for pairing with the JMlis LAN server.
class QrScannerScreen extends StatefulWidget {
  const QrScannerScreen({super.key});

  @override
  State<QrScannerScreen> createState() => _QrScannerScreenState();
}

class _QrScannerScreenState extends State<QrScannerScreen> {
  late final MobileScannerController _controller;
  bool _handled = false;
  bool _pickingImage = false;
  String? _statusMessage;
  DateTime? _lastWarningAt;

  @override
  void initState() {
    super.initState();
    _controller = MobileScannerController(
      detectionSpeed: DetectionSpeed.normal,
      detectionTimeoutMs: 400,
      formats: const [BarcodeFormat.qrCode],
    );
  }

  @override
  void dispose() {
    unawaited(_controller.dispose());
    super.dispose();
  }

  void _showWarning(String message) {
    final now = DateTime.now();
    if (_lastWarningAt != null &&
        now.difference(_lastWarningAt!) < const Duration(milliseconds: 1200) &&
        _statusMessage == message) {
      return;
    }
    _lastWarningAt = now;
    if (mounted) {
      setState(() => _statusMessage = message);
    }
  }

  Future<void> _completeWith(PairingConfig config) async {
    if (_handled) return;
    _handled = true;
    unawaited(HapticFeedback.mediumImpact());
    try {
      await _controller.stop();
    } catch (_) {}
    if (mounted) {
      Navigator.of(context).pop(config);
    }
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handled || _pickingImage) return;
    String? firstRaw;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue?.trim();
      if (raw == null || raw.isEmpty) continue;
      firstRaw ??= raw;
      final parsed = parsePairingPayload(raw);
      if (parsed != null) {
        unawaited(_completeWith(parsed));
        return;
      }
    }
    if (firstRaw != null) {
      _showWarning('未识别到 JMlis 配对二维码，请对准 Web 设置页中的二维码');
    }
  }

  Future<void> _pickAndAnalyzeImage() async {
    if (_handled || _pickingImage) return;
    setState(() {
      _pickingImage = true;
      _statusMessage = null;
    });
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.image,
        allowMultiple: false,
        withData: false,
      );
      if (picked == null || picked.files.isEmpty) return;
      final path = picked.files.single.path;
      if (path == null || path.isEmpty) return;

      final capture = await _controller.analyzeImage(
        path,
        formats: const [BarcodeFormat.qrCode],
      );
      if (!mounted) return;

      if (capture != null) {
        for (final barcode in capture.barcodes) {
          final raw = barcode.rawValue?.trim();
          if (raw == null || raw.isEmpty) continue;
          final parsed = parsePairingPayload(raw);
          if (parsed != null) {
            await _completeWith(parsed);
            return;
          }
        }
      }
      _showWarning('所选图片中未识别到有效的 JMlis 配对二维码');
    } catch (_) {
      if (mounted) {
        _showWarning('解析图片二维码失败，请直接对准二维码或使用手动粘贴');
      }
    } finally {
      if (mounted) {
        setState(() => _pickingImage = false);
      }
    }
  }

  Widget _buildScannerError(BuildContext context, MobileScannerException error) {
    final isPermissionDenied = error.errorCode == MobileScannerErrorCode.permissionDenied;
    final isUnsupported = error.errorCode == MobileScannerErrorCode.unsupported;
    final title = isPermissionDenied
        ? '未获得相机权限'
        : isUnsupported
            ? '当前设备不支持相机扫码'
            : '相机启动失败';
    final detail = isPermissionDenied
        ? '请在系统设置中允许 JMlis 访问相机，或点击下方从相册识别配对二维码。'
        : isUnsupported
            ? '可以使用下方「从相册识别二维码」，或返回设置页手动粘贴配对串。'
            : (error.errorDetails?.message ?? error.errorCode.message);

    return ColoredBox(
      color: CupertinoColors.black,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: LiquidGlassSurface(
            onDarkScene: true,
            borderRadius: LiquidTokens.radiusCard,
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  CupertinoIcons.exclamationmark_triangle,
                  color: LiquidTokens.darkIce,
                  size: 36,
                ),
                const SizedBox(height: 12),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: CupertinoColors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  detail,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: CupertinoColors.white.withValues(alpha: 0.78),
                    fontSize: 13,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
            errorBuilder: _buildScannerError,
            placeholderBuilder: (_) => const ColoredBox(
              color: CupertinoColors.black,
              child: Center(
                child: CupertinoActivityIndicator(color: CupertinoColors.white),
              ),
            ),
          ),
          const IgnorePointer(
            child: CustomPaint(
              painter: _ScannerOverlayPainter(),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      LiquidSpringControl(
                        onTap: () => Navigator.of(context).pop(),
                        child: const LiquidGlassSurface(
                          onDarkScene: true,
                          borderRadius: 999,
                          padding: EdgeInsets.all(10),
                          child: Icon(
                            CupertinoIcons.xmark,
                            size: 20,
                            color: CupertinoColors.white,
                          ),
                        ),
                      ),
                      const Text(
                        '扫码配对',
                        style: TextStyle(
                          color: CupertinoColors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      ValueListenableBuilder<MobileScannerState>(
                        valueListenable: _controller,
                        builder: (context, scannerState, _) {
                          final available = scannerState.isInitialized &&
                              scannerState.isRunning &&
                              scannerState.torchState != TorchState.unavailable;
                          if (!available) {
                            return const SizedBox(width: 40, height: 40);
                          }
                          final torchOn = scannerState.torchState == TorchState.on;
                          return LiquidSpringControl(
                            onTap: () => _controller.toggleTorch(),
                            child: LiquidGlassSurface(
                              onDarkScene: true,
                              borderRadius: 999,
                              padding: const EdgeInsets.all(10),
                              child: Icon(
                                torchOn ? CupertinoIcons.bolt_fill : CupertinoIcons.bolt,
                                size: 20,
                                color: torchOn ? LiquidTokens.darkIce : CupertinoColors.white,
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                  const Spacer(),
                  LiquidGlassSurface(
                    onDarkScene: true,
                    borderRadius: 18,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    child: Text(
                      _statusMessage ?? '将镜头对准 Web「系统设置 → 手机 App 局域网配对」中的二维码',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: _statusMessage != null
                            ? const Color(0xFFFFD166)
                            : CupertinoColors.white.withValues(alpha: 0.92),
                        fontSize: 13,
                        height: 1.4,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  LiquidSpringControl(
                    onTap: _pickingImage ? null : _pickAndAnalyzeImage,
                    child: LiquidGlassSurface(
                      onDarkScene: true,
                      borderRadius: 999,
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_pickingImage)
                            const CupertinoActivityIndicator(
                              color: CupertinoColors.white,
                              radius: 8,
                            )
                          else
                            const Icon(
                              CupertinoIcons.photo,
                              size: 18,
                              color: LiquidTokens.darkIce,
                            ),
                          const SizedBox(width: 8),
                          Text(
                            _pickingImage ? '正在识别图片...' : '从相册识别二维码',
                            style: const TextStyle(
                              color: CupertinoColors.white,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ScannerOverlayPainter extends CustomPainter {
  const _ScannerOverlayPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final boxSide = (size.shortestSide * 0.66).clamp(210.0, 280.0);
    final cutoutRect = Rect.fromCenter(
      center: Offset(size.width / 2, size.height * 0.45),
      width: boxSide,
      height: boxSide,
    );
    const radius = 24.0;
    final cutoutRRect = RRect.fromRectAndRadius(cutoutRect, const Radius.circular(radius));

    canvas.saveLayer(Offset.zero & size, Paint());
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0x99081014),
    );
    canvas.drawRRect(
      cutoutRRect,
      Paint()..blendMode = BlendMode.clear,
    );
    canvas.restore();

    // Subtle glass rim around viewfinder
    canvas.drawRRect(
      cutoutRRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = CupertinoColors.white.withValues(alpha: 0.25),
    );

    // Corner brackets
    final bracketPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.5
      ..strokeCap = StrokeCap.round
      ..color = LiquidTokens.darkIce;
    const arm = 24.0;
    final l = cutoutRect.left;
    final t = cutoutRect.top;
    final r = cutoutRect.right;
    final b = cutoutRect.bottom;

    final path = Path()
      // Top-left
      ..moveTo(l, t + radius + arm * 0.4)
      ..lineTo(l, t + radius)
      ..arcToPoint(Offset(l + radius, t), radius: const Radius.circular(radius))
      ..lineTo(l + radius + arm * 0.4, t)
      // Top-right
      ..moveTo(r - radius - arm * 0.4, t)
      ..lineTo(r - radius, t)
      ..arcToPoint(Offset(r, t + radius), radius: const Radius.circular(radius))
      ..lineTo(r, t + radius + arm * 0.4)
      // Bottom-right
      ..moveTo(r, b - radius - arm * 0.4)
      ..lineTo(r, b - radius)
      ..arcToPoint(Offset(r - radius, b), radius: const Radius.circular(radius))
      ..lineTo(r - radius - arm * 0.4, b)
      // Bottom-left
      ..moveTo(l + radius + arm * 0.4, b)
      ..lineTo(l + radius, b)
      ..arcToPoint(Offset(l, b - radius), radius: const Radius.circular(radius))
      ..lineTo(l, b - radius - arm * 0.4);

    canvas.drawPath(path, bracketPaint);
  }

  @override
  bool shouldRepaint(covariant _ScannerOverlayPainter oldDelegate) => false;
}
