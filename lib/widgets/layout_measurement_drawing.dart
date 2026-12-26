import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../theme/app_theme.dart' show kWorkshopFontFamily;
import '../domain/fitter/layout_geometry.dart';

/// Vector workshop drawing. Letters match the controls and result rows.
class LayoutMeasurementDrawing extends StatelessWidget {
  const LayoutMeasurementDrawing(
      {super.key,
      required this.description,
      required this.active,
      this.triangle,
      this.holes});
  final String description, active;
  final LayoutTriangle? triangle;
  final HoleLayout? holes;
  @override
  Widget build(BuildContext context) => Semantics(
      image: true,
      label: description,
      child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: AspectRatio(
              aspectRatio: 340 / 232,
              child: CustomPaint(
                  painter: _LayoutPainter(triangle, holes, active,
                      Theme.of(context).brightness == Brightness.dark)))));
}

class _LayoutPainter extends CustomPainter {
  _LayoutPainter(this.triangle, this.holes, this.active, this.dark);
  final LayoutTriangle? triangle;
  final HoleLayout? holes;
  final String active;
  final bool dark;
  Color get ink => dark ? const Color(0xffe6f4f4) : const Color(0xff153745);
  Color get paper => dark ? const Color(0xff13232e) : const Color(0xffebf4f6);
  Color get accent => dark ? const Color(0xff54e3c3) : const Color(0xff006857);
  Color get orange => dark ? const Color(0xffffb454) : const Color(0xff9a4300);
  Color color(String id) => id == active ? orange : accent;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 340, size.height / 232);
    canvas.drawColor(paper, BlendMode.srcOver);
    final grid = Paint()
      ..color = ink.withValues(alpha: .055)
      ..strokeWidth = .7;
    for (double x = 0; x <= 340; x += 16) {
      canvas.drawLine(Offset(x, 0), Offset(x, 232), grid);
    }
    for (double y = 0; y <= 232; y += 16) {
      canvas.drawLine(Offset(0, y), Offset(340, y), grid);
    }
    if (holes != null) {
      flange(canvas, holes!);
    } else {
      pipe(canvas, triangle!);
    }
    canvas.restore();
  }

  void line(Canvas c, Offset a, Offset b, Color color, [double width = 1.3]) {
    c.drawLine(
        a,
        b,
        Paint()
          ..color = color
          ..strokeWidth = width
          ..strokeCap = StrokeCap.round);
  }

  void tag(Canvas c, Offset at, String id) {
    final tp = TextPainter(
        text: TextSpan(
            text: id,
            style: TextStyle(
                fontFamily: kWorkshopFontFamily,
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: dark ? paper : Colors.white)),
        textDirection: TextDirection.ltr)
      ..layout();
    final rect = Rect.fromCenter(
        center: at, width: math.max(27, tp.width + 12), height: 25);
    c.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(7)),
        Paint()..color = color(id));
    tp.paint(c, at - tp.size.center(Offset.zero));
    tp.dispose();
  }

  void dim(Canvas c, Offset a, Offset b, String id, Offset label) {
    final tone = color(id);
    line(c, a, b, tone, id == active ? 2.5 : 1.55);
    final u = (b - a) / (b - a).distance;
    final v = Offset(-u.dy, u.dx);
    for (final sign in [-1.0, 1.0]) {
      final end = sign < 0 ? a : b;
      final base = end - u * (sign * math.min(8, (a - b).distance * .25));
      c.drawPath(
          Path()
            ..moveTo(end.dx, end.dy)
            ..lineTo((base + v * 3).dx, (base + v * 3).dy)
            ..lineTo((base - v * 3).dx, (base - v * 3).dy)
            ..close(),
          Paint()..color = tone);
    }
    tag(c, label, id);
  }

  void pipe(Canvas c, LayoutTriangle t) {
    final theta = t.angle.clamp(18.0, 63.0) * math.pi / 180;
    final span = math.min(217 / math.cos(theta), 141 / math.sin(theta));
    final delta = Offset(math.cos(theta), -math.sin(theta)) * span;
    final a = Offset(141 - delta.dx / 2, 104 - delta.dy / 2), b = a + delta;
    final foot = Offset(b.dx, a.dy);
    final faint = ink.withValues(alpha: .60);
    line(c, a, foot, faint);
    line(c, foot, b, faint);
    line(c, foot + const Offset(-11, 0), foot + const Offset(-11, -11), ink);
    line(c, foot + const Offset(-11, -11), foot + const Offset(0, -11), ink);
    c.drawArc(
        Rect.fromCircle(center: a, radius: 47),
        -theta,
        theta,
        false,
        Paint()
          ..color = color('α')
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
    c.save();
    c.translate(a.dx, a.dy);
    c.rotate(-theta);
    final tube = Rect.fromLTRB(0, -9, span, 9);
    c.drawRect(
        tube,
        Paint()
          ..shader = const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0xff516976),
                Color(0xffb0c1cb),
                Color(0xfff8ffff),
                Color(0xff869eab),
                Color(0xff304859)
              ]).createShader(tube));
    c.drawRect(
        tube,
        Paint()
          ..color = const Color(0xff415965)
          ..style = PaintingStyle.stroke);
    for (final x in [0.0, span]) {
      c.drawOval(Rect.fromCenter(center: Offset(x, 0), width: 7, height: 18),
          Paint()..color = const Color(0xff283a44));
      c.drawOval(
          Rect.fromCenter(center: Offset(x, 0), width: 7, height: 18),
          Paint()
            ..style = PaintingStyle.stroke
            ..color = const Color(0xffb9ccd4)
            ..strokeWidth = 2);
    }
    c.restore();
    final normal = Offset(delta.dy, -delta.dx) / span;
    for (final p in [a, b]) {
      line(c, p + normal * 10, p + normal * 34, faint);
    }
    dim(c, a + normal * 26, b + normal * 26, 'C', (a + b) / 2 + normal * 26);
    for (final p in [a, foot]) {
      line(c, p + const Offset(0, 5), Offset(p.dx, 211), faint);
    }
    for (final p in [b, foot]) {
      line(c, p + const Offset(6, 0), Offset(307, p.dy), faint);
    }
    dim(c, Offset(a.dx, 202), Offset(b.dx, 202), 'A', const Offset(141, 202));
    dim(c, Offset(297, b.dy), Offset(297, foot.dy), 'B',
        const Offset(297, 104));
    tag(c, a + Offset(59, -math.max(13.0, math.tan(theta / 2) * 58)), 'α');
  }

  void flange(Canvas c, HoleLayout h) {
    const o = Offset(150, 124);
    const r = 73.0;
    final steel = Paint()
      ..shader = const SweepGradient(colors: [
        Color(0xff778c9c),
        Color(0xffdee8ed),
        Color(0xff8196a3),
        Color(0xffe5eef1),
        Color(0xff758e9d),
        Color(0xffe8eff2),
        Color(0xff778c9c)
      ]).createShader(Rect.fromCircle(center: o, radius: 89));
    c.drawCircle(o, 90, Paint()..color = const Color(0xff496576));
    c.drawCircle(o, 88, steel);
    c.drawCircle(o, 54, Paint()..color = const Color(0xff657b87));
    c.drawCircle(o, 52, steel);
    c.drawCircle(o, 44, Paint()..color = const Color(0xff324955));
    c.drawCircle(o, 41, Paint()..color = paper);
    for (int i = 0; i < 60; i++) {
      c.drawArc(
          Rect.fromCircle(center: o, radius: r),
          i * math.pi / 30,
          .055,
          false,
          Paint()
            ..color = const Color(0xff374c55)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1);
    }
    Offset point(int i) =>
        o +
        Offset.fromDirection((2 * i + 1) * math.pi / h.holes - math.pi / 2, r);
    for (int i = 0; i < h.holes; i++) {
      final at = point(i);
      final radius = math.min(8.0, .68 * r * math.sin(math.pi / h.holes));
      c.drawCircle(
          at,
          radius,
          Paint()
            ..color = i == 0 || i == h.holes - 1
                ? const Color(0xffbe5600)
                : const Color(0xff334954));
      if (radius > 4) c.drawCircle(at, radius * .58, Paint()..color = paper);
    }
    line(c, const Offset(150, 32), const Offset(150, 218),
        ink.withValues(alpha: .5), .9);
    final a = point(-1), b = point(0);
    for (final p in [a, b]) {
      line(c, p, Offset(p.dx, 14), color('S'));
    }
    final tight = b.dx - a.dx < 45;
    if (tight) {
      line(c, Offset(b.dx, 19), const Offset(202, 19), color('S'));
    }
    dim(c, Offset(a.dx, 19), Offset(b.dx, 19), 'S',
        Offset(tight ? 208 : 150, 19));
    final faint = ink.withValues(alpha: .7);
    line(c, b, Offset(298, b.dy), faint);
    line(c, o, const Offset(298, 124), faint);
    dim(c, Offset(289, b.dy), const Offset(289, 124), 'Y',
        Offset(289, (o.dy + b.dy) / 2));
    dim(c, o - const Offset(r, 0), o + const Offset(r, 0), 'PCD', o);
    line(c, const Offset(33, 171), point((h.holes * .65).floor()), color('n'));
    tag(c, const Offset(29, 171), 'n');
  }

  @override
  bool shouldRepaint(_LayoutPainter old) =>
      triangle != old.triangle ||
      holes != old.holes ||
      active != old.active ||
      dark != old.dark;
}
