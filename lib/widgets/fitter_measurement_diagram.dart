import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../i18n/app_language.dart';

String _branchDegrees(double angle, bool english) {
  final label = angle.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
  return english ? label : label.replaceAll('.', ',');
}

enum FitterMeasurement {
  slope,
  elbowCut,
  rotation,
  offset,
  rollingOffset,
  reducer,
  pipeMass,
  bevel,
  expansion,
  saddle
}

/// Section or elevation explaining the input dimensions of a fitter calculation.
/// Dimensions are symbolic; the calculated values are shown in the result.
class FitterMeasurementDiagram extends StatelessWidget {
  const FitterMeasurementDiagram(this.measurement,
      {super.key, this.doubleBevel = false, this.branchAngle = 90,
      this.elbowBase = 90, this.elbowTarget, this.pipeWallRatio});
  final double elbowBase;
  final double? elbowTarget;
  final double? pipeWallRatio;
  final FitterMeasurement measurement;
  final bool doubleBevel;
  final double branchAngle;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final surface = colors.surfaceContainerLow;
    final description = switch (measurement) {
      FitterMeasurement.slope => context.tr(
          pl: 'Przekrój rury. D to średnica zewnętrzna, a Δh to odległość wzdłuż osi między górną i dolną krawędzią cięcia.',
          en: 'Pipe section. D is the outside diameter. Δh is the axial distance between the top and bottom edges of the cut.'),
      FitterMeasurement.elbowCut => context.tr(
          pl: 'Kolano w rzucie z góry. Oba łuki mierzy się od tego samego końca do linii cięcia pod kątem θ.',
          en: 'Plan of an elbow. Measure both arcs from the same end up to the cut at angle θ.'),
      FitterMeasurement.rotation => context.tr(
          pl: 'Widok na czoło rury. Od punktu początkowego odmierz po obwodzie długość s odpowiadającą kątowi θ.',
          en: 'Pipe end view. Mark the arc length s along the circumference from the starting point to the selected angle θ.'),
      FitterMeasurement.offset => context.tr(
          pl: 'Dwie równoległe osie oddalone o H. Skośny odcinek łączy dwa jednakowe kolana. CUT jest długością między ich czołami.',
          en: 'Parallel axes separated by H. The inclined piece joins two equal elbows. CUT is the length between their faces.'),
      FitterMeasurement.rollingOffset => context.tr(
          pl: 'Widok wzdłuż dwóch równoległych rur. Rise mierzy się pionowo między osiami, a Spread poziomo. Przekątna łączy środki rur w tym rzucie.',
          en: 'End view along two parallel pipes. Measure Rise vertically and Spread horizontally between centres. The diagonal joins the centres in this view.'),
      FitterMeasurement.reducer => context.tr(
          pl: 'Przekrój redukcji. L to długość części stożkowej, D1 i D2 to średnice jej końców. Od dużego końca do miejsca cięcia mierzy się x.',
          en: 'Reducer section. L is the conical length and D1 and D2 are its end diameters. Measure x from the large end to the cut.'),
      FitterMeasurement.pipeMass => context.tr(
          pl: 'Przekrój poprzeczny rury. OD mierzy się po zewnątrz. t obejmuje jedną grubość ścianki.',
          en: 'Pipe cross-section. OD spans the outside diameter. t is a single wall thickness.'),
      FitterMeasurement.bevel => context.tr(
          pl: 'Przekrój złącza. t to grubość blachy, b to wysokość progu przy grani, g to odstęp między elementami.',
          en: 'Joint cross-section. t is the wall thickness, b the root face height, and g the gap between the pieces.'),
      FitterMeasurement.saddle => context.tr(
          pl: 'Rura główna przebiega poziomo. Odgałęzienie dochodzi do niej pod kątem ${_branchDegrees(branchAngle, false)} stopni. D i d są średnicami zewnętrznymi rur.',
          en: 'The header runs horizontally. The branch meets it at ${_branchDegrees(branchAngle, true)} degrees. D and d are the outside pipe diameters.'),
      FitterMeasurement.expansion => context.tr(
          pl: 'Ta sama rura w dwóch temperaturach. L to długość początkowa, ΔL to zmiana długości przy zmianie temperatury.',
          en: 'The same pipe at two temperatures. L is the initial length. ΔL is the length change due to temperature.'),
    };
    return Semantics(
      image: true,
      label: description,
      child: Container(
        margin: const EdgeInsets.only(bottom: 16),
        decoration: BoxDecoration(
          color: surface,
          border: Border.all(color: colors.outlineVariant),
          borderRadius: BorderRadius.circular(12),
        ),
        width: double.infinity,
        height: 116,
        child: CustomPaint(
            painter: _MeasurementPainter(
          measurement: measurement,
          doubleBevel: doubleBevel,
          branchAngle: branchAngle,
          elbowBase: elbowBase,
          elbowTarget: elbowTarget,
          pipeWallRatio: pipeWallRatio,
          english: context.language == AppLanguage.en,
          outline: colors.onSurfaceVariant,
          wall: colors.surfaceContainerHighest,
          dimension: colors.primary,
          background: surface,
          textStyle: Theme.of(context).textTheme.labelMedium!.copyWith(
                color: colors.primary,
                fontWeight: FontWeight.w700,
              ),
        )),
      ),
    );
  }
}

class _MeasurementPainter extends CustomPainter {
  const _MeasurementPainter({
    required this.measurement,
    required this.doubleBevel,
    required this.branchAngle,
    required this.elbowBase,
    required this.elbowTarget,
    required this.pipeWallRatio,
    required this.english,
    required this.outline,
    required this.wall,
    required this.dimension,
    required this.background,
    required this.textStyle,
  });
  final FitterMeasurement measurement;
  final bool doubleBevel, english;
  final double elbowBase;
  final double? elbowTarget;
  final double? pipeWallRatio;
  final double branchAngle;
  final Color outline, wall, dimension, background;
  final TextStyle textStyle;

  Paint _line(Color c, [double w = 1.5]) => Paint()
    ..color = c
    ..style = PaintingStyle.stroke
    ..strokeWidth = w
    ..strokeJoin = StrokeJoin.round;
  Paint _solid(Color c) => Paint()..color = c;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = math.min((size.width - 16) / 320, (size.height - 8) / 106);
    if (scale <= 0) return;
    canvas.save();
    canvas.translate(
        (size.width - 320 * scale) / 2, (size.height - 106 * scale) / 2);
    canvas.scale(scale);
    switch (measurement) {
      case FitterMeasurement.slope:
        _part(canvas, [
          const Offset(76, 20),
          const Offset(209, 20),
          const Offset(232, 81),
          const Offset(76, 81)
        ]);
        _dash(canvas, const Offset(65, 51), const Offset(242, 51));
        _lineBetween(canvas, const Offset(209, 20), const Offset(232, 81),
            dimension, 2.6);
        _measure(canvas, const Offset(55, 20), const Offset(55, 81), 'D',
            const Offset(-13, 0));
        _extension(canvas, const Offset(209, 22), const Offset(209, 94));
        _extension(canvas, const Offset(232, 83), const Offset(232, 94));
        _measure(canvas, const Offset(209, 92), const Offset(232, 92), 'Δh',
            const Offset(34, 0));
      case FitterMeasurement.elbowCut:
        const c = Offset(155, 17);
        const unit = math.pi / 180;
        Offset radial(double r, double a) =>
            c + Offset(math.cos(a * unit) * r, math.sin(a * unit) * r);
        final innerEnd = radial(56, 180 - elbowBase);
        final shape = Path()
          ..moveTo(67, 17)
          ..arcTo(Rect.fromCircle(center: c, radius: 88), math.pi,
              -elbowBase * unit, false)
          ..lineTo(innerEnd.dx, innerEnd.dy)
          ..arcTo(Rect.fromCircle(center: c, radius: 56),
              (180 - elbowBase) * unit, elbowBase * unit, false)
          ..close();
        canvas.drawPath(shape, _solid(wall));
        canvas.drawPath(shape, _line(outline));
        final target = elbowTarget ?? elbowBase / 2;
        final angle = 180 - target;
        _dash(canvas, c, radial(89, angle));
        _lineBetween(
            canvas, radial(56, angle), radial(88, angle), dimension, 2.6);
        _lineBetween(
            canvas, const Offset(67, 17), const Offset(99, 17), dimension, 2.6);
        _extension(canvas, c, const Offset(98, 17));
        canvas.drawArc(Rect.fromCircle(center: c, radius: 29), math.pi,
            -target * unit, false, _line(dimension));
        final degrees = target.toString().replaceFirst(RegExp(r'\.0$'), '');
        final value = elbowTarget == null
            ? 'θ'
            : '${english ? degrees : degrees.replaceAll('.', ',')}°';
        _text(canvas, value, const Offset(209, 15));
        _leader(canvas, radial(87, angle), const Offset(182, 85),
            english ? 'outer arc' : 'łuk zewn.');
        _leader(canvas, radial(56, angle), const Offset(196, 49),
            english ? 'inner arc' : 'łuk wewn.');
      case FitterMeasurement.rotation:
        const c = Offset(150, 53);
        canvas.drawCircle(c, 38, _solid(wall));
        canvas.drawCircle(c, 38, _line(outline));
        canvas.drawCircle(c, 29, _solid(background));
        canvas.drawCircle(c, 29, _line(outline));
        const start = -math.pi / 2, sweep = math.pi * .67;
        final end = c +
            Offset(math.cos(start + sweep) * 38, math.sin(start + sweep) * 38);
        _dash(canvas, c, const Offset(150, 14));
        _dash(canvas, c, end);
        canvas.drawArc(Rect.fromCircle(center: c, radius: 38), start, sweep,
            false, _line(dimension, 3.2));
        canvas.drawArc(Rect.fromCircle(center: c, radius: 17), start, sweep,
            false, _line(dimension));
        canvas.drawCircle(const Offset(150, 15), 3, _solid(dimension));
        canvas.drawCircle(end, 3, _solid(dimension));
        _text(canvas, 'θ', const Offset(165, 43));
        _leader(canvas, const Offset(176, 26), const Offset(210, 20), 's');
      case FitterMeasurement.rollingOffset:
        const lower = Offset(86, 73), upper = Offset(215, 25);
        for (final centre in [lower, upper]) {
          canvas.drawCircle(centre, 12, _solid(wall));
          canvas.drawCircle(centre, 12, _line(outline));
          canvas.drawCircle(centre, 8, _solid(background));
          canvas.drawCircle(centre, 8, _line(outline));
          canvas.drawCircle(centre, 1.8, _solid(dimension));
        }
        _dash(canvas, lower, upper);
        _extension(canvas, const Offset(86, 86), const Offset(86, 100));
        _extension(canvas, const Offset(215, 40), const Offset(215, 100));
        _measure(canvas, const Offset(86, 93), const Offset(215, 93), 'Spread', const Offset(0, -8));
        _extension(canvas, const Offset(58, 25), const Offset(201, 25));
        _extension(canvas, const Offset(58, 73), const Offset(72, 73));
        _measure(canvas, const Offset(64, 25), const Offset(64, 73), 'Rise', const Offset(-18, 0));
        _text(canvas, english ? 'End view' : 'Widok od czoła', const Offset(255, 67));
      case FitterMeasurement.offset:
        final route = Path()
          ..moveTo(35, 78)
          ..lineTo(91, 78)
          ..quadraticBezierTo(99, 78, 104, 73)
          ..lineTo(163, 23)
          ..quadraticBezierTo(169, 18, 175, 18)
          ..lineTo(235, 18);
        canvas.drawPath(route, _line(outline, 14));
        canvas.drawPath(route, _line(wall, 11));
        _dash(canvas, const Offset(25, 78), const Offset(101, 78));
        _dash(canvas, const Offset(164, 18), const Offset(257, 18));
        _extension(canvas, const Offset(98, 78), const Offset(257, 78));
        _measure(canvas, const Offset(247, 18), const Offset(247, 78), 'H',
            const Offset(14, 0));
        _lineBetween(
            canvas, const Offset(108, 63), const Offset(117, 74), dimension, 2);
        _lineBetween(
            canvas, const Offset(149, 28), const Offset(158, 39), dimension, 2);
        _leader(canvas, const Offset(132, 50), const Offset(180, 57), 'CUT');
      case FitterMeasurement.reducer:
        _part(canvas, [
          const Offset(86, 21),
          const Offset(224, 37),
          const Offset(224, 65),
          const Offset(86, 81)
        ]);
        _dash(canvas, const Offset(77, 51), const Offset(235, 51));
        _lineBetween(canvas, const Offset(159, 29.5), const Offset(159, 72.5),
            dimension, 2.5);
        _measure(canvas, const Offset(67, 21), const Offset(67, 81), 'D1',
            const Offset(-17, 0));
        _measure(canvas, const Offset(242, 37), const Offset(242, 65), 'D2',
            const Offset(17, 0));
        _measure(canvas, const Offset(86, 94), const Offset(224, 94), 'L',
            Offset.zero);
        _measure(canvas, const Offset(86, 12), const Offset(159, 12), 'x',
            Offset.zero);
      case FitterMeasurement.pipeMass:
        const c = Offset(145, 50);
        canvas.drawCircle(c, 34, _solid(wall));
        canvas.drawCircle(c, 34, _line(outline));
        final inner = pipeWallRatio == null ? 23.0 : 34.0 - 68 * pipeWallRatio!;
        canvas.drawCircle(c, inner, _solid(background));
        canvas.drawCircle(c, inner, _line(outline));
        _extension(canvas, const Offset(111, 50), const Offset(111, 95));
        _extension(canvas, const Offset(179, 50), const Offset(179, 95));
        _measure(canvas, const Offset(111, 92), const Offset(179, 92), 'OD',
            Offset.zero);
        _lineBetween(
            canvas, Offset(145 + inner, 50), const Offset(179, 50), dimension, 3);
        _leader(canvas, Offset(145 + (inner + 34) / 2, 49), const Offset(207, 30), 't');
      case FitterMeasurement.bevel:
        const left = Offset(148, 0), right = Offset(170, 0);
        final upperLand = doubleBevel ? 46.0 : 63.0,
            lowerLand = doubleBevel ? 57.0 : 77.0;
        final leftLip = doubleBevel ? 118.0 : left.dx,
            rightLip = doubleBevel ? 200.0 : right.dx;
        _part(canvas, [
          const Offset(70, 21),
          const Offset(118, 21),
          Offset(left.dx, upperLand),
          Offset(left.dx, lowerLand),
          Offset(leftLip, 77),
          const Offset(70, 77)
        ]);
        _part(canvas, [
          const Offset(200, 21),
          const Offset(244, 21),
          const Offset(244, 77),
          Offset(rightLip, 77),
          Offset(right.dx, lowerLand),
          Offset(right.dx, upperLand)
        ]);
        _measure(canvas, const Offset(54, 21), const Offset(54, 77), 't',
            const Offset(-12, 0));
        _lineBetween(canvas, Offset(left.dx, upperLand),
            Offset(left.dx, lowerLand), dimension, 2.7);
        _leader(canvas, Offset(left.dx, (upperLand + lowerLand) / 2),
            const Offset(106, 56), 'b');
        _extension(canvas, Offset(left.dx, lowerLand), const Offset(148, 96));
        _extension(canvas, Offset(right.dx, lowerLand), const Offset(170, 96));
        _measure(canvas, const Offset(148, 93), const Offset(170, 93), 'g',
            const Offset(27, 0));
      case FitterMeasurement.saddle:
        _saddle(canvas);
      case FitterMeasurement.expansion:
        _part(canvas, [
          const Offset(61, 25),
          const Offset(202, 25),
          const Offset(202, 43),
          const Offset(61, 43)
        ]);
        _part(canvas, [
          const Offset(61, 60),
          const Offset(246, 60),
          const Offset(246, 78),
          const Offset(61, 78)
        ]);
        _lineBetween(canvas, const Offset(202, 60), const Offset(246, 60),
            dimension, 2.5);
        _dash(canvas, const Offset(202, 47), const Offset(202, 98));
        _extension(canvas, const Offset(246, 79), const Offset(246, 98));
        _measure(canvas, const Offset(61, 13), const Offset(202, 13), 'L',
            Offset.zero);
        _measure(canvas, const Offset(202, 92), const Offset(246, 92), 'ΔL',
            Offset.zero);
    }
    canvas.restore();
  }

  void _saddle(Canvas c) {
    final angle = branchAngle.clamp(15, 90) * math.pi / 180;
    final along = Offset(math.cos(angle), -math.sin(angle));
    final normal = Offset(math.sin(angle), math.cos(angle));
    const joint = Offset(132, 65);
    final end = joint + along * 46;
    const radius = 9.0;
    final contact = Offset(radius / math.sin(angle), 0);
    _part(c, const [
      Offset(62, 65),
      Offset(270, 65),
      Offset(270, 96),
      Offset(62, 96)
    ]);
    _part(c, [
      joint - contact,
      end - normal * radius,
      end + normal * radius,
      joint + contact
    ]);
    _dash(c, const Offset(57, 80.5), const Offset(276, 80.5));
    _dash(c, joint, end + along * 7);
    _measure(c, const Offset(51, 65), const Offset(51, 96), 'D',
        const Offset(-12, 0));
    final cap = end + along * 6;
    _measure(c, cap - normal * radius, cap + normal * radius, 'd', along * 9);
    _leader(c, joint + along * 24 + normal * radius, const Offset(209, 18),
        english ? 'branch' : 'odgałęzienie');
    _text(c, english ? 'header' : 'rura główna', const Offset(216, 82));
    c.drawArc(Rect.fromCircle(center: joint, radius: 27), -angle, angle, false,
        _line(dimension, 1.2));
    _text(c, '${_branchDegrees(branchAngle, english)}°', joint + const Offset(86, -11));
  }

  void _part(Canvas c, List<Offset> vertices) {
    final p = Path()..addPolygon(vertices, true);
    c.drawPath(p, _solid(wall));
    c.drawPath(p, _line(outline));
  }

  void _lineBetween(Canvas c, Offset a, Offset b, Color color, double width) =>
      c.drawLine(a, b, _line(color, width));
  void _extension(Canvas c, Offset a, Offset b) =>
      c.drawLine(a, b, _line(outline.withValues(alpha: .6), .8));
  void _dash(Canvas c, Offset a, Offset b) {
    final delta = b - a, unit = delta / delta.distance;
    for (double x = 0; x < delta.distance; x += 7) {
      c.drawLine(a + unit * x, a + unit * math.min(x + 4, delta.distance),
          _line(outline.withValues(alpha: .7), 1));
    }
  }

  void _leader(Canvas c, Offset point, Offset end, String label) {
    c.drawLine(point, end, _line(dimension, 1));
    c.drawCircle(point, 1.8, _solid(dimension));
    _text(c, label, end + Offset(end.dx > point.dx ? 4 : -4, 0),
        align: end.dx > point.dx ? TextAlign.left : TextAlign.right);
  }

  void _measure(
      Canvas c, Offset a, Offset b, String label, Offset labelOffset) {
    final u = (b - a) / (b - a).distance, n = Offset(-u.dy, u.dx);
    c.drawLine(a, b, _line(dimension, 1.2));
    for (final (tip, dir) in [(a, u), (b, -u)]) {
      final p = Path()
        ..addPolygon([tip, tip + dir * 5 + n * 2, tip + dir * 5 - n * 2], true);
      c.drawPath(p, _solid(dimension));
    }
    _text(c, label, (a + b) / 2 + labelOffset);
  }

  void _text(Canvas c, String value, Offset center,
      {TextAlign align = TextAlign.center}) {
    final text = TextPainter(
        text: TextSpan(text: value, style: textStyle),
        textDirection: TextDirection.ltr)
      ..layout();
    final dx = switch (align) {
      TextAlign.left => 0.0,
      TextAlign.right => text.width,
      _ => text.width / 2
    };
    final origin = center - Offset(dx, text.height / 2);
    c.drawRRect(
        RRect.fromRectAndRadius(
            (origin & text.size).inflate(1.7), const Radius.circular(2)),
        _solid(background));
    text.paint(c, origin);
    text.dispose();
  }

  @override
  bool shouldRepaint(_MeasurementPainter old) =>
      measurement != old.measurement ||
      doubleBevel != old.doubleBevel ||
      branchAngle != old.branchAngle ||
      elbowBase != old.elbowBase ||
      elbowTarget != old.elbowTarget ||
      pipeWallRatio != old.pipeWallRatio ||
      english != old.english ||
      outline != old.outline ||
      wall != old.wall ||
      dimension != old.dimension ||
      background != old.background ||
      textStyle != old.textStyle;
}
