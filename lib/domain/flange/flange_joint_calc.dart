/// Kalkulator kołnierzy, śrub i dokręcania — czysta arytmetyka, bez UI.
///
/// Długość szpilki / śruby:
///   L = t₁ + t₂ + g + n_nakr · m + 2 · p
/// t — grubość kołnierza z przylgą (EN: C2 typ 11; ASME: tf + RF),
/// g — grubość uszczelki nominalna, m — wysokość nakrętki, p — występ
/// gwintu za nakrętką (domyślnie jeden skok). Wynik w górę do 5 mm (EN)
/// albo 1/4" (ASME).
///
/// Moment: T = K · F · d, F = frac · Rp0.2 · A_s — ten sam model co
/// „Moment śrub”. Momenty są ORIENTACYJNE; obowiązuje procedura projektowa
/// i karta smarowania.
///
/// Kolejność: wzór krzyżowy (najpierw naprzeciwległa, potem najbardziej
/// oddalona od już dociągniętych). Przejścia 30 / 60 / 100 %.
library;

import 'dart:math' as math;

import '../bolting/bolt_torque.dart';
import '../bolting/stud_length.dart';
import 'flange_joint_tables.dart';

const kTightenPasses = <double>[0.30, 0.60, 1.00];

const double kMinNutFactor = 0.08;
const double kMaxNutFactor = 0.30;
const double kMinPreload = 0.30;
const double kMaxPreload = 0.90;
const double kMaxGasketMm = 40;
const double kMaxThicknessMm = 200;

enum FlangeJointProblem {
  unknownFlange,
  gasketInvalid,
  thicknessInvalid,
  nutFactorInvalid,
  preloadInvalid,
  torqueFailed,
}

class FlangeJointInput {
  final FlangeStandard standard;
  final int dn;
  final int rating;
  final double gasketMm;
  final double? thicknessOverrideMm;
  final bool studs;
  final double nutFactor;
  final double preloadFraction;
  final String grade;

  const FlangeJointInput({
    required this.standard,
    required this.dn,
    required this.rating,
    required this.gasketMm,
    this.thicknessOverrideMm,
    this.studs = true,
    required this.nutFactor,
    required this.preloadFraction,
    required this.grade,
  });
}

class TightenPass {
  final double fraction;
  final double torqueNm;
  const TightenPass(this.fraction, this.torqueNm);

  int get percent => (fraction * 100).round();
}

class FlangeJointResult {
  final FlangeJointSpec spec;
  final FlangeNutSpec nut;
  final double thicknessMm;
  final double gasketMm;
  final double requiredLengthMm;
  final double orderLengthMm;
  final String orderLengthLabel;
  final double? catalogStudMm;
  final String? catalogStudLabel;
  final double torqueNm;
  final double preloadN;
  final List<int> crossOrder;
  final List<TightenPass> passes;
  final String wrenchLabel;
  final int nutCount;
  final String? notePl;
  final String? noteEn;

  const FlangeJointResult({
    required this.spec,
    required this.nut,
    required this.thicknessMm,
    required this.gasketMm,
    required this.requiredLengthMm,
    required this.orderLengthMm,
    required this.orderLengthLabel,
    required this.catalogStudMm,
    required this.catalogStudLabel,
    required this.torqueNm,
    required this.preloadN,
    required this.crossOrder,
    required this.passes,
    required this.wrenchLabel,
    required this.nutCount,
    required this.notePl,
    required this.noteEn,
  });
}

sealed class FlangeJointOutcome {
  const FlangeJointOutcome();
}

class FlangeJointOk extends FlangeJointOutcome {
  final FlangeJointResult result;
  const FlangeJointOk(this.result);
}

class FlangeJointInvalid extends FlangeJointOutcome {
  final List<FlangeJointProblem> problems;
  const FlangeJointInvalid(this.problems);
}

bool _finitePositive(double? v, {required double max, bool allowZero = false}) =>
    v != null && v.isFinite && (allowZero ? v >= 0 : v > 0) && v <= max;

bool _finiteIn(double? v, double min, double max) =>
    v != null && v.isFinite && v >= min && v <= max;

/// Kolejność dokręcania na krzyż. Śruby numerowane 1…n zgodnie z ruchem
/// wskazówek, 1 u góry. Zwraca numery w kolejności dociągania.
List<int> crossTightenOrder(int boltCount) {
  if (boltCount < 1) {
    throw ArgumentError.value(boltCount, 'boltCount', 'musi być ≥ 1');
  }
  if (boltCount == 1) return const [1];
  final used = List<bool>.filled(boltCount, false);
  final order = <int>[];
  var index = 0;
  used[0] = true;
  order.add(1);
  while (order.length < boltCount) {
    final opposite = (index + boltCount ~/ 2) % boltCount;
    if (!used[opposite]) {
      used[opposite] = true;
      order.add(opposite + 1);
      index = opposite;
      continue;
    }
    var best = -1;
    var bestScore = -1;
    for (var c = 0; c < boltCount; c++) {
      if (used[c]) continue;
      var minDist = boltCount;
      for (final s in order) {
        final d = (c - (s - 1)).abs();
        final dist = math.min(d, boltCount - d);
        if (dist < minDist) minDist = dist;
      }
      if (minDist > bestScore) {
        bestScore = minDist;
        best = c;
      }
    }
    used[best] = true;
    order.add(best + 1);
    index = best;
  }
  return order;
}

int _stepsUp(double valueMm, double stepMm) {
  final steps = (valueMm / stepMm - 1e-12).ceil();
  return valueMm > 0 && steps == 0 ? 1 : steps;
}

String _quarterLabel(int quarters) {
  final whole = quarters ~/ 4;
  final q = quarters % 4;
  if (q == 0) return '$whole"';
  if (q == 2) return '$whole-1/2"';
  return '$whole-$q/4"';
}

TorqueBoltSize? _torqueSize(FlangeJointSpec spec) {
  if (!spec.metricBolt) return flangeBoltSize(spec.boltLabel);
  final area = kMetricStressAreaMm2[spec.boltLabel];
  final pitch = kMetricPitchMm[spec.boltLabel];
  if (area == null || pitch == null) return null;
  final d = int.parse(spec.boltLabel.substring(1));
  return MetricTorqueBolt(d, pitch, area);
}

double? _smys(FlangeJointSpec spec, String grade) {
  if (spec.metricBolt) {
    if (grade != '8.8' && grade != '10.9') return null;
    return metricRp02Mpa(grade, spec.boltLabel).toDouble();
  }
  final smys = kBoltGradeSmysMpa[grade];
  return smys?.toDouble();
}

FlangeJointOutcome computeFlangeJoint(FlangeJointInput input) {
  final problems = <FlangeJointProblem>[];
  final spec = lookupFlangeJoint(input.standard, input.dn, input.rating);
  if (spec == null) problems.add(FlangeJointProblem.unknownFlange);
  if (!_finitePositive(input.gasketMm, max: kMaxGasketMm, allowZero: true)) {
    problems.add(FlangeJointProblem.gasketInvalid);
  }
  if (input.thicknessOverrideMm != null &&
      !_finitePositive(input.thicknessOverrideMm, max: kMaxThicknessMm)) {
    problems.add(FlangeJointProblem.thicknessInvalid);
  }
  if (!_finiteIn(input.nutFactor, kMinNutFactor, kMaxNutFactor)) {
    problems.add(FlangeJointProblem.nutFactorInvalid);
  }
  if (!_finiteIn(input.preloadFraction, kMinPreload, kMaxPreload)) {
    problems.add(FlangeJointProblem.preloadInvalid);
  }
  if (problems.isNotEmpty) return FlangeJointInvalid(problems);

  final nut = lookupNut(spec!);
  final size = _torqueSize(spec);
  final smys = _smys(spec, input.grade);
  if (nut == null || size == null || smys == null) {
    return const FlangeJointInvalid([FlangeJointProblem.torqueFailed]);
  }

  late final BoltTorqueResult torque;
  try {
    torque = boltTorque(
      size: size,
      smysMpa: smys,
      nutFactor: input.nutFactor,
      preloadFraction: input.preloadFraction,
    );
  } on ArgumentError {
    return const FlangeJointInvalid([FlangeJointProblem.torqueFailed]);
  }

  final t = input.thicknessOverrideMm ?? spec.flangeThicknessMm;
  final nuts = input.studs ? 2 : 1;
  final protrusion = nut.pitchMm;
  final required =
      2 * t + input.gasketMm + nuts * nut.heightMm + 2 * protrusion;
  if (!required.isFinite || required <= 0) {
    return const FlangeJointInvalid([FlangeJointProblem.thicknessInvalid]);
  }

  late final double orderMm;
  late final String orderLabel;
  if (spec.metricBolt) {
    final steps = _stepsUp(required, 5);
    orderMm = steps * 5.0;
    orderLabel = '${orderMm.toStringAsFixed(0)} mm';
  } else {
    final steps = _stepsUp(required, kMmPerQuarterInch);
    orderMm = steps * kMmPerQuarterInch;
    orderLabel = '${_quarterLabel(steps)} (${orderMm.toStringAsFixed(1)} mm)';
  }

  double? catalogMm;
  String? catalogLabel;
  if (!spec.metricBolt && spec.dn <= 300) {
    final looked = lookupAsmeStud(spec.dn, spec.rating, FlangeFacing.rf);
    if (looked is StudFound) {
      catalogMm = looked.stud.lengthMm;
      catalogLabel = _quarterLabel(looked.stud.lengthQuarterIn);
    }
  }

  return FlangeJointOk(FlangeJointResult(
    spec: spec,
    nut: nut,
    thicknessMm: t,
    gasketMm: input.gasketMm,
    requiredLengthMm: required,
    orderLengthMm: orderMm,
    orderLengthLabel: orderLabel,
    catalogStudMm: catalogMm,
    catalogStudLabel: catalogLabel,
    torqueNm: torque.torqueNm,
    preloadN: torque.preloadN,
    crossOrder: crossTightenOrder(spec.boltCount),
    passes: [
      for (final f in kTightenPasses) TightenPass(f, torque.torqueNm * f),
    ],
    wrenchLabel: nut.wrenchLabel,
    nutCount: nuts,
    notePl: spec.notePl,
    noteEn: spec.noteEn,
  ));
}

String flangeJointShareText(FlangeJointResult r, {required bool en}) {
  final s = r.spec;
  final buf = StringBuffer();
  if (en) {
    buf.writeln('Flange joint — ${s.ratingLabel} ${s.npsLabel}');
    buf.writeln('Bolts: ${s.boltCount} × ${s.boltLabel}');
    buf.writeln('PCD ${s.pcdMm.toStringAsFixed(1)} mm, hole ${s.holeMm.toStringAsFixed(1)} mm');
    buf.writeln('Stud/bolt length ${r.orderLengthLabel} (required ${r.requiredLengthMm.toStringAsFixed(1)} mm)');
    buf.writeln('Wrench ${r.wrenchLabel}');
    buf.writeln('Target torque ${r.torqueNm.toStringAsFixed(0)} N·m (indicative)');
    buf.writeln('Cross order: ${r.crossOrder.join(' → ')}');
    for (final p in r.passes) {
      buf.writeln('Pass ${p.percent} %: ${p.torqueNm.toStringAsFixed(0)} N·m');
    }
    buf.writeln(
        'Torques are indicative. Follow the design procedure and lubricant chart.');
  } else {
    buf.writeln('Połączenie kołnierzowe — ${s.ratingLabel} ${s.npsLabel}');
    buf.writeln('Śruby: ${s.boltCount} × ${s.boltLabel}');
    buf.writeln(
        'Podziałowa ${s.pcdMm.toStringAsFixed(1)} mm, otwór ${s.holeMm.toStringAsFixed(1)} mm');
    buf.writeln(
        'Długość szpilki/śruby ${r.orderLengthLabel} (wymagane ${r.requiredLengthMm.toStringAsFixed(1)} mm)');
    buf.writeln('Klucz ${r.wrenchLabel}');
    buf.writeln(
        'Moment docelowy ${r.torqueNm.toStringAsFixed(0)} N·m (orientacyjny)');
    buf.writeln('Kolejność na krzyż: ${r.crossOrder.join(' → ')}');
    for (final p in r.passes) {
      buf.writeln('Przejście ${p.percent} %: ${p.torqueNm.toStringAsFixed(0)} N·m');
    }
    buf.writeln(
        'Momenty są orientacyjne. Obowiązuje procedura projektowa i karta smaru.');
  }
  return buf.toString();
}
