import 'package:flutter/cupertino.dart';
import 'package:qr/qr.dart';

/// Pure-Dart QR code widget rendered on a high-contrast white plate
/// so mobile cameras scan reliably in both light and dark desktop themes.
class QrCodeView extends StatelessWidget {
  final String data;
  final double size;
  final EdgeInsetsGeometry padding;
  final double borderRadius;
  final Color moduleColor;
  final Color backgroundColor;

  const QrCodeView({
    super.key,
    required this.data,
    this.size = 164,
    this.padding = const EdgeInsets.all(12),
    this.borderRadius = 12,
    this.moduleColor = const Color(0xFF132529),
    this.backgroundColor = CupertinoColors.white,
  });

  @override
  Widget build(BuildContext context) {
    final trimmed = data.trim();
    if (trimmed.isEmpty) {
      return SizedBox(width: size, height: size);
    }
    QrImage qrImage;
    try {
      final qrCode = QrCode.fromData(
        data: trimmed,
        errorCorrectLevel: QrErrorCorrectLevel.M,
      );
      qrImage = QrImage(qrCode);
    } catch (_) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: BorderRadius.circular(borderRadius),
        ),
        alignment: Alignment.center,
        child: Icon(
          CupertinoIcons.qrcode,
          size: size * 0.35,
          color: moduleColor.withValues(alpha: 0.35),
        ),
      );
    }

    return Container(
      width: size,
      height: size,
      padding: padding,
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(
          color: const Color(0x1A202929),
          width: 0.8,
        ),
      ),
      child: CustomPaint(
        painter: _QrCodePainter(
          qrImage: qrImage,
          color: moduleColor,
        ),
      ),
    );
  }
}

class _QrCodePainter extends CustomPainter {
  final QrImage qrImage;
  final Color color;

  const _QrCodePainter({
    required this.qrImage,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final count = qrImage.moduleCount;
    if (count <= 0 || size.isEmpty) return;
    final moduleW = size.width / count;
    final moduleH = size.height / count;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = false;

    for (var row = 0; row < count; row++) {
      for (var col = 0; col < count; col++) {
        if (qrImage.isDark(row, col)) {
          final left = col * moduleW;
          final top = row * moduleH;
          final rect = Rect.fromLTRB(
            left,
            top,
            left + moduleW + 0.3,
            top + moduleH + 0.3,
          );
          canvas.drawRect(rect, paint);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrCodePainter oldDelegate) =>
      oldDelegate.qrImage != qrImage || oldDelegate.color != color;
}
