/// Rozwinięcie powierzchni rury na owijkę 1:1.
///
/// Trzy tryby warsztatowe:
///   * cięcie skośne (miter) — płaszczyzna tnąca pod kątem α od prostopadłej,
///   * siodło / wpięcie rura w rurę — 90° albo skos 30–90°, z przesunięciem
///     osi i wyborem średnicy cięcia (OD albo ID gałęzi),
///   * kolano segmentowe — kąt pojedynczego cięcia, półsegment i segment
///     środkowy.
///
/// Współrzędne szablonu:
///   x — łuk po obwodzie od 0°, mm (nie cięciwa),
///   y — wysokość od linii bazowej, mm.
///
/// Czysty Dart, bez Fluttera.
library;

import 'dart:math' as math;

/// Największa średnica, którą jeszcze da się owinąć i wydrukować w limicie kafli.
const double kWrapMaxOdMm = 2000;

/// Najmniejsza średnica rury, mm.
const double kWrapMinOdMm = 6;

enum WrapMode { miter, saddle, segmentedBend }

enum WrapCutDiameter {
  /// Przecięcie powierzchni zewnętrznych — owijka na OD gałęzi.
  outside,

  /// Gałąź liczona po średnicy wewnętrznej (dopasowanie do przylgi kolektora).
  inside,
}

enum WrapIssue {
  od,
  headerOd,
  branchOd,
  branchExceedsHeader,
  wall,
  cutAngle,
  saddleAngle,
  bendAngle,
  welds,
  radius,
  radiusTooSmall,
  offset,
  offsetMissesHeader,
  divisions,
  step,
  margin,
  insideDiameter,
  nonFinite,
}

class WrapPoint {
  /// Kąt po obwodzie, °, 0…360.
  final double phiDeg;

  /// Łuk po obwodzie od 0°, mm.
  final double xMm;

  /// Wysokość od linii bazowej, mm.
  final double yMm;

  const WrapPoint(this.phiDeg, this.xMm, this.yMm);
}

class WrapStation {
  final double phiDeg;
  final double xMm;
  final double yMm;
  final String mark;

  const WrapStation({
    required this.phiDeg,
    required this.xMm,
    required this.yMm,
    required this.mark,
  });
}

/// Wejście jednego z trzech trybów. Pola nieużywane w danym trybie są ignorowane.
class WrapTemplateInput {
  final WrapMode mode;

  /// Średnica zewnętrzna rury owijanej (gałąź / rura cięta), mm.
  final double odMm;

  /// Grubość ścianki rury owijanej, mm. 0 = nie podano.
  final double wallMm;

  /// Średnica wewnętrzna, mm. Gdy > 0, ma pierwszeństwo przed [wallMm].
  final double idMm;

  /// Kąt cięcia skośnego od płaszczyzny prostopadłej do osi, °.
  final double cutAngleDeg;

  /// Liczba równych podziałów obwodu (np. 12 / 16 / 24 / 36). 0 = użyj [stepMm].
  final int divisions;

  /// Krok po obwodzie, mm. Używany, gdy [divisions] == 0.
  final double stepMm;

  /// Naddatek / margines bazowy dodawany do każdej rzędnej, mm.
  final double marginMm;

  /// Średnica zewnętrzna kolektora, mm.
  final double headerOdMm;

  /// Kąt wpięcia osi gałęzi do osi kolektora, ° (90 = prostopadle).
  final double saddleAngleDeg;

  /// Przesunięcie osiowe (mimośród) gałęzi względem osi kolektora, mm.
  final double offsetMm;

  final WrapCutDiameter cutDiameter;

  /// Całkowity kąt kolana segmentowego, °.
  final double bendAngleDeg;

  /// Liczba spoin / cięć kolana.
  final int welds;

  /// Promień gięcia po osi, mm.
  final double radiusMm;

  const WrapTemplateInput({
    required this.mode,
    required this.odMm,
    this.wallMm = 0,
    this.idMm = 0,
    this.cutAngleDeg = 45,
    this.divisions = 16,
    this.stepMm = 0,
    this.marginMm = 0,
    this.headerOdMm = 0,
    this.saddleAngleDeg = 90,
    this.offsetMm = 0,
    this.cutDiameter = WrapCutDiameter.outside,
    this.bendAngleDeg = 90,
    this.welds = 3,
    this.radiusMm = 0,
  });
}

class SegmentedBendLayout {
  /// Zmiana kierunku na jednej spoinie, °.
  final double jointDeflectionDeg;

  /// Kąt cięcia końca segmentu od prostopadłej, °.
  final double cutAngleDeg;

  /// Różnica grzbiet − gardło na jednym cięciu, mm.
  final double cutDropMm;

  final double halfCentreMm;
  final double halfThroatMm;
  final double halfHeelMm;

  /// Null, gdy kolano ma tylko jedną spoinę (dwa półsegmenty).
  final double? midCentreMm;
  final double? midThroatMm;
  final double? midHeelMm;
  final int midCount;

  const SegmentedBendLayout({
    required this.jointDeflectionDeg,
    required this.cutAngleDeg,
    required this.cutDropMm,
    required this.halfCentreMm,
    required this.halfThroatMm,
    required this.halfHeelMm,
    required this.midCentreMm,
    required this.midThroatMm,
    required this.midHeelMm,
    required this.midCount,
  });
}

class WrapTemplate {
  final WrapTemplateInput input;
  final List<WrapIssue> issues;
  final double wrapOdMm;
  final double cutOdMm;
  final double insideDiameterMm;
  final double circumferenceMm;
  final double minYMm;
  final double maxYMm;
  final double cutAngleDeg;
  final List<WrapPoint> samples;
  final List<WrapStation> stations;
  final SegmentedBendLayout? bend;

  /// Najmniejszy parametr osiowy siodła (płaszczyzna najdłuższych końców), mm.
  final double saddleTipMm;

  const WrapTemplate({
    required this.input,
    required this.issues,
    required this.wrapOdMm,
    required this.cutOdMm,
    required this.insideDiameterMm,
    required this.circumferenceMm,
    required this.minYMm,
    required this.maxYMm,
    required this.cutAngleDeg,
    required this.samples,
    required this.stations,
    required this.bend,
    this.saddleTipMm = 0,
  });

  bool get isValid => issues.isEmpty;

  double get amplitudeMm => math.max(0, maxYMm - minYMm);

  /// Wysokość krzywej w punkcie łuku [xMm] (interpolacja po kącie).
  double yAtArc(double xMm) {
    if (!isValid || circumferenceMm <= 0) return 0;
    var x = xMm % circumferenceMm;
    if (x < 0) x += circumferenceMm;
    final phi = x / circumferenceMm * 360.0;
    return yAtPhi(phi);
  }

  double yAtPhi(double phiDeg) {
    if (!isValid) return 0;
    var phi = phiDeg % 360.0;
    if (phi < 0) phi += 360.0;
    return _rawY(phi) + input.marginMm;
  }

  double _rawY(double phiDeg) {
    switch (input.mode) {
      case WrapMode.miter:
      case WrapMode.segmentedBend:
        return miterHeightMm(
          odMm: wrapOdMm,
          cutAngleDeg: cutAngleDeg,
          phiDeg: phiDeg,
        );
      case WrapMode.saddle:
        return saddleHeightMm(
          headerOdMm: input.headerOdMm,
          branchCutOdMm: cutOdMm,
          angleDeg: input.saddleAngleDeg,
          offsetMm: input.offsetMm,
          phiDeg: phiDeg,
          tipMm: saddleTipMm,
        );
    }
  }
}

double wrapCircumferenceMm(double odMm) => math.pi * odMm;

double wrapInsideDiameterMm({
  required double odMm,
  double wallMm = 0,
  double idMm = 0,
}) {
  if (idMm > 0) return idMm;
  if (wallMm > 0) return odMm - 2 * wallMm;
  return odMm;
}

/// Wysokość cięcia skośnego: y = (OD/2)·(1 − cos φ)·tg α.
/// φ = 0 to gardło (najkrótsza tworząca), φ = 180° to grzbiet.
double miterHeightMm({
  required double odMm,
  required double cutAngleDeg,
  required double phiDeg,
}) {
  final phi = phiDeg * math.pi / 180.0;
  final alpha = cutAngleDeg * math.pi / 180.0;
  return (odMm / 2.0) * (1.0 - math.cos(phi)) * math.tan(alpha);
}

/// Parametr osiowy przecięcia walców (siodło), mm od osi kolektora wzdłuż gałęzi.
///
/// Kolektor: oś X, y² + z² = Rh².
/// Gałąź: oś u = (cos θ, 0, sin θ), baza e1 = (sin θ, 0, −cos θ), e2 = (0, 1, 0).
/// φ = 0 leży w płaszczyźnie osi. Przesunięcie [offsetMm] idzie wzdłuż e2.
double? saddleAxialMm({
  required double headerOdMm,
  required double branchCutOdMm,
  required double angleDeg,
  required double offsetMm,
  required double phiDeg,
}) {
  final rh = headerOdMm / 2.0;
  final rb = branchCutOdMm / 2.0;
  final theta = angleDeg * math.pi / 180.0;
  final phi = (phiDeg == 360 ? 0.0 : phiDeg) * math.pi / 180.0;
  final sinT = math.sin(theta);
  final cosT = math.cos(theta);
  if (sinT.abs() < 1e-12) return null;
  final transverse = rb * math.sin(phi) + offsetMm;
  final disc = (rh - transverse) * (rh + transverse);
  if (disc < -1e-9) return null;
  final height = math.sqrt(math.max(0.0, disc));
  return (height + rb * cosT * math.cos(phi)) / sinT;
}

/// Płaszczyzna najdłuższych końców siodła (minimum parametru osiowego), mm.
double? saddleTipPlaneMm({
  required double headerOdMm,
  required double branchCutOdMm,
  required double angleDeg,
  required double offsetMm,
}) {
  var tMin = double.infinity;
  // Gęsta próbka + okolice 0/90/180/270 łapią minimum także przy mimośrodzie.
  for (var i = 0; i <= 720; i++) {
    final sample = saddleAxialMm(
      headerOdMm: headerOdMm,
      branchCutOdMm: branchCutOdMm,
      angleDeg: angleDeg,
      offsetMm: offsetMm,
      phiDeg: i * 0.5,
    );
    if (sample != null && sample < tMin) tMin = sample;
  }
  return tMin.isFinite ? tMin : null;
}

/// Wysokość siodła od najdłuższych końców (y = 0) w stronę korpusu gałęzi.
double saddleHeightMm({
  required double headerOdMm,
  required double branchCutOdMm,
  required double angleDeg,
  required double offsetMm,
  required double phiDeg,
  double? tipMm,
}) {
  final t = saddleAxialMm(
    headerOdMm: headerOdMm,
    branchCutOdMm: branchCutOdMm,
    angleDeg: angleDeg,
    offsetMm: offsetMm,
    phiDeg: phiDeg,
  );
  if (t == null) return double.nan;
  final tMin = tipMm ??
      saddleTipPlaneMm(
        headerOdMm: headerOdMm,
        branchCutOdMm: branchCutOdMm,
        angleDeg: angleDeg,
        offsetMm: offsetMm,
      );
  if (tMin == null || !tMin.isFinite) return double.nan;
  return math.max(0.0, t - tMin);
}

List<WrapIssue> validateWrapInput(WrapTemplateInput i) {
  final issues = <WrapIssue>[];
  bool bad(double v) => !v.isFinite;

  if (bad(i.odMm) ||
      bad(i.wallMm) ||
      bad(i.idMm) ||
      bad(i.cutAngleDeg) ||
      bad(i.stepMm) ||
      bad(i.marginMm) ||
      bad(i.headerOdMm) ||
      bad(i.saddleAngleDeg) ||
      bad(i.offsetMm) ||
      bad(i.bendAngleDeg) ||
      bad(i.radiusMm)) {
    issues.add(WrapIssue.nonFinite);
    return issues;
  }

  if (!(i.odMm >= kWrapMinOdMm) || i.odMm > kWrapMaxOdMm) {
    issues.add(WrapIssue.od);
  }
  if (i.wallMm < 0 || (i.wallMm > 0 && i.wallMm >= i.odMm / 2.0)) {
    issues.add(WrapIssue.wall);
  }
  if (i.idMm < 0 || (i.idMm > 0 && (i.idMm >= i.odMm || i.idMm < kWrapMinOdMm))) {
    issues.add(WrapIssue.insideDiameter);
  }
  final id = wrapInsideDiameterMm(odMm: i.odMm, wallMm: i.wallMm, idMm: i.idMm);
  if (id <= 0 || id > i.odMm) {
    issues.add(WrapIssue.insideDiameter);
  }
  if (i.marginMm < 0 || i.marginMm > 200) {
    issues.add(WrapIssue.margin);
  }
  if (i.divisions != 0 && (i.divisions < 4 || i.divisions > 72)) {
    issues.add(WrapIssue.divisions);
  }
  if (i.divisions == 0) {
    if (!(i.stepMm > 0) || i.stepMm > wrapCircumferenceMm(i.odMm) / 4) {
      issues.add(WrapIssue.step);
    }
  }

  switch (i.mode) {
    case WrapMode.miter:
      if (i.cutAngleDeg < 5 || i.cutAngleDeg > 60) {
        issues.add(WrapIssue.cutAngle);
      }
      break;
    case WrapMode.saddle:
      if (!(i.headerOdMm >= kWrapMinOdMm) || i.headerOdMm > kWrapMaxOdMm) {
        issues.add(WrapIssue.headerOd);
      }
      final cutOd = i.cutDiameter == WrapCutDiameter.inside ? id : i.odMm;
      if (!(cutOd >= kWrapMinOdMm)) {
        issues.add(WrapIssue.branchOd);
      }
      if (i.headerOdMm > 0 && cutOd > i.headerOdMm + 1e-9) {
        issues.add(WrapIssue.branchExceedsHeader);
      }
      if (i.saddleAngleDeg < 30 || i.saddleAngleDeg > 90) {
        issues.add(WrapIssue.saddleAngle);
      }
      if (i.offsetMm.abs() > kWrapMaxOdMm) {
        issues.add(WrapIssue.offset);
      } else if (i.headerOdMm > 0 &&
          cutOd > 0 &&
          i.offsetMm.abs() + cutOd / 2.0 > i.headerOdMm / 2.0 + 1e-9) {
        issues.add(WrapIssue.offsetMissesHeader);
      }
      if (i.cutDiameter == WrapCutDiameter.inside &&
          i.wallMm <= 0 &&
          i.idMm <= 0) {
        issues.add(WrapIssue.wall);
      }
      break;
    case WrapMode.segmentedBend:
      if (i.bendAngleDeg <= 0 || i.bendAngleDeg > 180) {
        issues.add(WrapIssue.bendAngle);
      }
      if (i.welds < 2 || i.welds > 8) {
        issues.add(WrapIssue.welds);
      }
      if (i.welds >= 2) {
        final beta = (i.bendAngleDeg / i.welds) / 2.0;
        if (beta <= 0 || beta >= 90) {
          issues.add(WrapIssue.cutAngle);
        }
        if (!(i.radiusMm > 0)) {
          issues.add(WrapIssue.radius);
        } else if (i.odMm > 0 && i.radiusMm <= i.odMm / 2.0) {
          issues.add(WrapIssue.radiusTooSmall);
        }
      }
  }
  return issues;
}

int wrapDivisionCount(WrapTemplateInput i) {
  if (i.divisions >= 4) return i.divisions;
  final circ = wrapCircumferenceMm(i.odMm);
  if (!(i.stepMm > 0) || circ <= 0) return 16;
  return math.max(4, (circ / i.stepMm).round());
}

String wrapStationMark(double phiDeg) {
  final p = ((phiDeg % 360) + 360) % 360;
  if ((p - 0).abs() < 1e-6 || (p - 360).abs() < 1e-6) return '0° GÓRA';
  if ((p - 90).abs() < 1e-6) return '90° BOK';
  if ((p - 180).abs() < 1e-6) return '180° DÓŁ';
  if ((p - 270).abs() < 1e-6) return '270° BOK';
  return '${_trimAngle(p)}°';
}

String _trimAngle(double v) {
  if ((v - v.roundToDouble()).abs() < 1e-9) return v.round().toString();
  return v.toStringAsFixed(1);
}

WrapTemplate computeWrapTemplate(WrapTemplateInput input) {
  final issues = validateWrapInput(input);
  final od = input.odMm;
  final id = wrapInsideDiameterMm(
    odMm: od.isFinite ? od : 0,
    wallMm: input.wallMm.isFinite ? input.wallMm : 0,
    idMm: input.idMm.isFinite ? input.idMm : 0,
  );
  final cutOd = input.mode == WrapMode.saddle &&
          input.cutDiameter == WrapCutDiameter.inside
      ? id
      : od;
  final circ = od.isFinite && od > 0 ? wrapCircumferenceMm(od) : 0.0;

  var cutAngle = input.cutAngleDeg;
  SegmentedBendLayout? bend;
  if (input.mode == WrapMode.segmentedBend && issues.isEmpty) {
    bend = _segmentedLayout(input);
    cutAngle = bend.cutAngleDeg;
  }

  if (issues.isNotEmpty) {
    return WrapTemplate(
      input: input,
      issues: issues,
      wrapOdMm: od,
      cutOdMm: cutOd,
      insideDiameterMm: id,
      circumferenceMm: circ,
      minYMm: 0,
      maxYMm: 0,
      cutAngleDeg: cutAngle,
      samples: const [],
      stations: const [],
      bend: bend,
    );
  }

  var tipMm = 0.0;
  if (input.mode == WrapMode.saddle) {
    tipMm = saddleTipPlaneMm(
          headerOdMm: input.headerOdMm,
          branchCutOdMm: cutOd,
          angleDeg: input.saddleAngleDeg,
          offsetMm: input.offsetMm,
        ) ??
        0;
  }

  final n = wrapDivisionCount(input);
  final stations = <WrapStation>[
    for (var k = 0; k <= n; k++)
      () {
        final phi = 360.0 * k / n;
        final y =
            _heightFor(input, cutAngle, cutOd, phi, tipMm) + input.marginMm;
        return WrapStation(
          phiDeg: phi,
          xMm: circ * phi / 360.0,
          yMm: y,
          mark: wrapStationMark(phi == 360 ? 0 : phi),
        );
      }(),
  ];

  const sampleCount = 361;
  final samples = <WrapPoint>[
    for (var k = 0; k < sampleCount; k++)
      () {
        final phi = 360.0 * k / (sampleCount - 1);
        final y =
            _heightFor(input, cutAngle, cutOd, phi, tipMm) + input.marginMm;
        return WrapPoint(phi, circ * phi / 360.0, y);
      }(),
  ];

  var minY = double.infinity;
  var maxY = -double.infinity;
  for (final p in samples) {
    if (p.yMm < minY) minY = p.yMm;
    if (p.yMm > maxY) maxY = p.yMm;
  }

  return WrapTemplate(
    input: input,
    issues: const [],
    wrapOdMm: od,
    cutOdMm: cutOd,
    insideDiameterMm: id,
    circumferenceMm: circ,
    minYMm: minY,
    maxYMm: maxY,
    cutAngleDeg: cutAngle,
    samples: List.unmodifiable(samples),
    stations: List.unmodifiable(stations),
    bend: bend,
    saddleTipMm: tipMm,
  );
}

double _heightFor(
  WrapTemplateInput input,
  double cutAngle,
  double cutOd,
  double phi,
  double tipMm,
) {
  switch (input.mode) {
    case WrapMode.miter:
    case WrapMode.segmentedBend:
      return miterHeightMm(
        odMm: input.odMm,
        cutAngleDeg: cutAngle,
        phiDeg: phi,
      );
    case WrapMode.saddle:
      return saddleHeightMm(
        headerOdMm: input.headerOdMm,
        branchCutOdMm: cutOd,
        angleDeg: input.saddleAngleDeg,
        offsetMm: input.offsetMm,
        phiDeg: phi,
        tipMm: tipMm,
      );
  }
}

SegmentedBendLayout _segmentedLayout(WrapTemplateInput i) {
  final alpha = i.bendAngleDeg / i.welds;
  final beta = alpha / 2.0;
  final tb = math.tan(beta * math.pi / 180.0);
  final d = i.odMm;
  final r = i.radiusMm;
  return SegmentedBendLayout(
    jointDeflectionDeg: alpha,
    cutAngleDeg: beta,
    cutDropMm: d * tb,
    halfCentreMm: r * tb,
    halfThroatMm: (r - d / 2.0) * tb,
    halfHeelMm: (r + d / 2.0) * tb,
    midCentreMm: i.welds > 1 ? 2 * r * tb : null,
    midThroatMm: i.welds > 1 ? 2 * (r - d / 2.0) * tb : null,
    midHeelMm: i.welds > 1 ? 2 * (r + d / 2.0) * tb : null,
    midCount: math.max(0, i.welds - 1),
  );
}

/// Gęsta próbka krzywej do rysowania, z błędem cięciwy ≤ [maxErrorMm].
List<WrapPoint> refineWrapCurve(WrapTemplate template, {double maxErrorMm = 0.05}) {
  if (!template.isValid) return const [];
  final circ = template.circumferenceMm;
  final result = <WrapPoint>[template.samples.first];

  void refine(WrapPoint a, WrapPoint b, int level) {
    var error = 0.0;
    for (final f in const [0.25, 0.5, 0.75]) {
      final x = a.xMm + (b.xMm - a.xMm) * f;
      final actual = template.yAtArc(x);
      final linear = a.yMm + (b.yMm - a.yMm) * f;
      error = math.max(error, (actual - linear).abs());
    }
    if (error > maxErrorMm && level < 16) {
      final midX = (a.xMm + b.xMm) / 2.0;
      final mid = WrapPoint(midX / circ * 360.0, midX, template.yAtArc(midX));
      refine(a, mid, level + 1);
      refine(mid, b, level + 1);
    } else {
      result.add(b);
    }
  }

  for (var i = 1; i < template.samples.length; i++) {
    refine(template.samples[i - 1], template.samples[i], 0);
  }
  return List.unmodifiable(result);
}
