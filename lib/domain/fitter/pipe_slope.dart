// Pure pipe-slope geometry behind "Spadek rury"
// (lib/screens/pipe_slope_screen.dart). No Flutter imports — the screen and
// the voice assistant both get their numbers from here; pinned by
// test/domain/fitter/pipe_slope_test.dart.
//
// Pipe slope formulas (length = horizontal projection, not the sloping pipe):
//   Rise  = Length × slope% / 100
//   Angle = atan(Rise / Length) = atan(slope% / 100)  [in degrees]
//   mm per metre = slope% × 10
//
// Verification (Length=6000mm, slope=1%):
//   Rise = 6000 × 0.01 = 60mm
//   Angle = atan(0.01) ≈ 0.5729°
//   mm/m  = 10

import 'dart:math' as math;
import '../../utils/decimal_parse.dart';

/// One solved slope: all three related dimensions plus the derived angle and
/// mm per horizontal metre. Lengths in mm, slope in %, angle in degrees.
class PipeSlopeResult {
  const PipeSlopeResult({
    required this.lengthMm,
    required this.riseMm,
    required this.slopePct,
    required this.angleDeg,
    required this.mmPerM,
  });

  /// Horizontal projection of the run, mm.
  final double lengthMm;

  /// Height difference between the ends, mm.
  final double riseMm;
  final double slopePct;

  /// Slope angle from the horizontal, degrees.
  final double angleDeg;

  /// Height difference per horizontal metre, mm/m.
  final double mmPerM;

  /// Centreline distance between the two reference points, before allowances.
  /// Scaling avoids squaring a very large or very small projection directly.
  double? get inclinedLengthMm {
    final longer = math.max(lengthMm, riseMm);
    if (longer == 0) return 0;
    final ratio = math.min(lengthMm, riseMm) / longer;
    final distance = longer * math.sqrt(1 + ratio * ratio);
    return distance.isFinite ? distance : null;
  }
}

bool _positive(double v) => v.isFinite && v > 0;

double _deg(double rad) => rad * 180.0 / math.pi;

PipeSlopeResult? _finite(PipeSlopeResult r) => [
      r.lengthMm,
      r.riseMm,
      r.slopePct,
      r.angleDeg,
      r.mmPerM
    ].every((v) => v.isFinite)
        ? r
        : null;

/// Rise over a horizontal [lengthMm] at [slopePct] % ("Długość → Wznios").
/// `null` unless both inputs are finite and > 0 and the result is finite.
PipeSlopeResult? slopeRiseFromLength({
  required double lengthMm,
  required double slopePct,
}) {
  if (!_positive(lengthMm) || !_positive(slopePct)) return null;
  return _finite(PipeSlopeResult(
    lengthMm: lengthMm,
    riseMm: lengthMm * slopePct / 100.0,
    slopePct: slopePct,
    angleDeg: _deg(math.atan(slopePct / 100.0)),
    mmPerM: slopePct * 10.0,
  ));
}

/// Horizontal length that gives [riseMm] at [slopePct] % ("Wznios → Długość").
/// `null` unless both inputs are finite and > 0 and the result is finite.
PipeSlopeResult? slopeLengthFromRise({
  required double riseMm,
  required double slopePct,
}) {
  if (!_positive(riseMm) || !_positive(slopePct)) return null;
  return _finite(PipeSlopeResult(
    lengthMm: riseMm / (slopePct / 100.0),
    riseMm: riseMm,
    slopePct: slopePct,
    angleDeg: _deg(math.atan(slopePct / 100.0)),
    mmPerM: slopePct * 10.0,
  ));
}

/// Slope % of a run with horizontal [lengthMm] and [riseMm] ("Wyznacz %").
/// The angle is atan(rise / length), exactly as the screen computes it.
/// `null` unless both inputs are finite and > 0 and the result is finite.
PipeSlopeResult? slopeFromLengthAndRise({
  required double lengthMm,
  required double riseMm,
}) {
  if (!_positive(lengthMm) || !_positive(riseMm)) return null;
  final slopePct = (riseMm / lengthMm) * 100.0;
  return _finite(PipeSlopeResult(
    lengthMm: lengthMm,
    riseMm: riseMm,
    slopePct: slopePct,
    angleDeg: _deg(math.atan(riseMm / lengthMm)),
    mmPerM: slopePct * 10.0,
  ));
}

/// Slope angle from the horizontal for [slopePct] %: atan(% / 100), degrees.
/// 1 % is not 1°. `null` unless [slopePct] is finite and > 0.
double? slopeAngleDeg(double slopePct) =>
    _positive(slopePct) ? _deg(math.atan(slopePct / 100.0)) : null;

/// Height difference per horizontal metre for [slopePct] %: % × 10, mm/m.
/// `null` unless [slopePct] is finite and > 0 (and the result is finite).
double? slopeMmPerM(double slopePct) {
  if (!_positive(slopePct)) return null;
  final v = slopePct * 10.0;
  return v.isFinite ? v : null;
}

/// Rise : horizontal-run ratio as percent; no rounded preset substitution.
double? slopePercentFromRatio(double rise, double run) {
  if (!_positive(rise) || !_positive(run)) return null;
  final percent = (rise / run) * 100;
  return _positive(percent) ? percent : null;
}

/// Reads the percentage or rise:run ratio printed on a drawing.
double? parsePipeSlopePercent(String input) {
  final parts = input.trim().split(':');
  if (parts.length == 2) {
    final rise = parseDecimal(parts.first);
    final run = parseDecimal(parts.last);
    if (rise == null || run == null) return null;
    return slopePercentFromRatio(rise, run);
  }
  if (parts.length != 1) return null;
  final percent = parseDecimal(parts.single.replaceFirst(RegExp(r'%$'), ''));
  return percent != null && _positive(percent) ? percent : null;
}

/// The first value is entered exactly. The second is a percentage for display.
const pipeSlopePresets = <(String, String)>[
  ('1:200', '0.5'),
  ('1:150', '≈0.67'),
  ('1:100', '1'),
  ('1:50', '2'),
];

/// Rzędne obu końców dotyczą tego samego punktu przekroju i układu odniesienia.
double? slopeEndElevationMeters({
  required double startMeters,
  required double riseMm,
  required bool downward,
}) {
  if (!startMeters.isFinite || !riseMm.isFinite || riseMm < 0) return null;
  final delta = riseMm / 1000;
  final end = downward ? startMeters - delta : startMeters + delta;
  return end.isFinite ? end : null;
}
