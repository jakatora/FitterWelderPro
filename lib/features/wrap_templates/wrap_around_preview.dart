import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import 'wrap_around_template_math.dart';

/// Podgląd rozwinięcia 2D: skala w mm, siatka, osie 0/90/180/270.
class WrapAroundPreview extends StatelessWidget {
  const WrapAroundPreview({
    super.key,
    required this.template,
    this.height = 220,
  });

  final WrapTemplate template;
  final double height;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Semantics(
      label: 'wrap-preview',
      child: SizedBox(
        key: const ValueKey('wrap-preview'),
        height: height,
        width: double.infinity,
        child: CustomPaint(
          painter: WrapAroundPreviewPainter(
            template: template,
            dark: dark,
          ),
        ),
      ),
    );
  }
}

class WrapAroundPreviewPainter extends CustomPainter {
  WrapAroundPreviewPainter({required this.template, required this.dark});

  final WrapTemplate template;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final bg = dark ? const Color(0xFF1B2422) : const Color(0xFFF7FBFA);
    final grid = dark ? const Color(0xFF3D524C) : const Color(0xFFD5E0DB);
    final axis = dark ? const Color(0xFFE8F2EE) : kText;
    final cut = dark ? const Color(0xFFFFB086) : const Color(0xFFC2410C);
    final base = dark ? const Color(0xFF8CE5CE) : kArc;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(10)),
      Paint()..color = bg,
    );
    if (!template.isValid || template.circumferenceMm <= 0) {
      final tp = TextPainter(
        text: TextSpan(
          text: '—',
          style: TextStyle(
              color: axis, fontSize: 16, fontFamily: kWorkshopFontFamily),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset((size.width - tp.width) / 2, (size.height - tp.height) / 2));
      return;
    }

    const left = 36.0, right = 10.0, top = 18.0, bottom = 28.0;
    final plotW = math.max(10.0, size.width - left - right);
    final plotH = math.max(10.0, size.height - top - bottom);
    final yMax = math.max(template.maxYMm, 1.0) * 1.08;
    final xMax = template.circumferenceMm;

    Offset map(double x, double y) => Offset(
          left + x / xMax * plotW,
          top + plotH - y / yMax * plotH,
        );

    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    final stepX = _niceStep(xMax);
    final stepY = _niceStep(yMax);
    for (var x = 0.0; x <= xMax + 1e-6; x += stepX) {
      final a = map(x, 0);
      final b = map(x, yMax);
      canvas.drawLine(a, b, gridPaint);
    }
    for (var y = 0.0; y <= yMax + 1e-6; y += stepY) {
      final a = map(0, y);
      final b = map(xMax, y);
      canvas.drawLine(a, b, gridPaint);
    }

    final axisPaint = Paint()
      ..color = axis
      ..strokeWidth = 1.2;
    canvas.drawLine(map(0, 0), map(xMax, 0), axisPaint);
    canvas.drawLine(map(0, 0), map(0, yMax), axisPaint);

    for (final phi in const [0.0, 90.0, 180.0, 270.0, 360.0]) {
      final x = xMax * phi / 360.0;
      final p = map(x, 0);
      canvas.drawLine(p, map(x, yMax), Paint()
        ..color = base.withValues(alpha: 0.55)
        ..strokeWidth = 1);
      _label(canvas, '${phi.toInt()}°', Offset(p.dx - 10, size.height - 20), axis, 10);
    }

    _label(canvas, '0', Offset(4, map(0, 0).dy - 6), axis, 10);
    _label(canvas, yMax.toStringAsFixed(0), Offset(2, top - 2), axis, 10);
    _label(canvas, 'mm', Offset(4, top + 12), axis, 9);

    final path = Path();
    final curve = template.samples;
    for (var i = 0; i < curve.length; i++) {
      final p = map(curve[i].xMm, curve[i].yMm);
      if (i == 0) {
        path.moveTo(p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = cut
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );

    canvas.drawLine(
      map(0, 0),
      map(xMax, 0),
      Paint()
        ..color = base
        ..strokeWidth = 1.6,
    );
  }

  void _label(Canvas canvas, String text, Offset at, Color color, double size) {
    final tp = TextPainter(
      text: TextSpan(
          text: text,
          style: TextStyle(
              color: color, fontSize: size, fontFamily: kWorkshopFontFamily)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, at);
  }

  double _niceStep(double span) {
    if (span <= 20) return 5;
    if (span <= 50) return 10;
    if (span <= 120) return 20;
    if (span <= 300) return 50;
    if (span <= 800) return 100;
    return 200;
  }

  @override
  bool shouldRepaint(covariant WrapAroundPreviewPainter oldDelegate) =>
      oldDelegate.template != template || oldDelegate.dark != dark;
}
