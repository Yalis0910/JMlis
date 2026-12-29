import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../core/i18n/app_i18n.dart';
import '../../core/network/pairing_uri.dart';
import '../../core/platform/platform_capabilities.dart';
import '../theme/liquid_glass_theme.dart';
import '../widgets/liquid_glass.dart';

/// Full-screen QR code scanner for pairing with the JMlis LAN server.
class QrScannerScreen extends ConsumerStatefulWidget {
  const QrScannerScreen({super.key});

  @override
  ConsumerState<QrScannerScreen> createState() => _QrScannerScreenState();
}

class _QrScannerScreenState extends ConsumerState<QrScannerScreen> {
  MobileScannerController? _controller;
  bool _handled = false;
  bool _pickingImage = false;
  String? _statusMessage;
  DateTime? _lastWarningAt;

  @override
  void initState() {
    super.initState();
    if (!supportsCameraQrScan) return;
    _controller = MobileScannerController(
      detectionSpeed: DetectionSpeed.normal,
      detectionTimeoutMs: 400,
      formats: const [BarcodeFormat.qrCode],
    );
  }

  @override
  void dispose() {
    final ctrl = _controller;
    if (ctrl != null) {
      unawaited(ctrl.dispose());
    }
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
      await _controller?.stop();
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
      _showWarning(ref.read(appI18nProvider).s.qrInvalid);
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

      final ctrl = _controller;
      if (ctrl == null) return;
      final capture = await ctrl.analyzeImage(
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
      _showWarning(ref.read(appI18nProvider).s.qrImageNotFound);
    } catch (_) {
      if (mounted) {
        _showWarning(ref.read(appI18nProvider).s.qrImageParseFailed);
      }
    } finally {
      if (mounted) {
        setState(() => _pickingImage = false);
      }
    }
  }

  Widget _buildScannerError(BuildContext context, MobileScannerException error) {
    final i18n = ref.watch(appI18nProvider);
    final isPermissionDenied = error.errorCode == MobileScannerErrorCode.permissionDenied;
    final isUnsupported = error.errorCode == MobileScannerErrorCode.unsupported;
    final title = isPermissionDenied
        ? i18n.s.qrNoPermissionTitle
        : isUnsupported
            ? i18n.s.qrUnsupportedTitle
            : i18n.s.qrFailedTitle;
    final detail = isPermissionDenied
        ? i18n.s.qrNoPermissionMsg
        : isUnsupported
            ? i18n.s.qrUnsupportedMsg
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
    final controller = _controller;
    if (!supportsCameraQrScan || controller == null) {
      final i18n = ref.watch(appI18nProvider);
      return CupertinoPageScaffold(
        backgroundColor: LiquidTokens.canvas(context),
        navigationBar: CupertinoNavigationBar(
          middle: Text(i18n.s.qrTitle),
          leading: CupertinoButton(
            padding: EdgeInsets.zero,
            onPressed: () => Navigator.of(context).pop(),
            child: const Icon(CupertinoIcons.chevron_back),
          ),
        ),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  CupertinoIcons.qrcode_viewfinder,
                  size: 48,
                  color: LiquidTokens.muted(context),
                ),
                const SizedBox(height: 12),
                Text(
                  i18n.s.qrUnsupportedTitle,
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                Text(
                  i18n.s.qrUnsupportedMsg,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13.5, color: LiquidTokens.muted(context)),
                ),
                const SizedBox(height: 18),
                CupertinoButton.filled(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(i18n.s.ok),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: controller,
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
                      Text(
                        ref.watch(appI18nProvider).s.qrTitle,
                        style: const TextStyle(
                          color: CupertinoColors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      ValueListenableBuilder<MobileScannerState>(
                        valueListenable: controller,
                        builder: (context, scannerState, _) {
                          final available = scannerState.isInitialized &&
                              scannerState.isRunning &&
                              scannerState.torchState != TorchState.unavailable;
                          if (!available) {
                            return const SizedBox(width: 40, height: 40);
                          }
                          final torchOn = scannerState.torchState == TorchState.on;
                          return LiquidSpringControl(
                            onTap: () => controller.toggleTorch(),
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
                      _statusMessage ?? ref.watch(appI18nProvider).s.qrHint,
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
                            _pickingImage ? ref.watch(appI18nProvider).s.qrAnalyzing : ref.watch(appI18nProvider).s.qrPickFromAlbum,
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
