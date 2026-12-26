import 'dart:math' as math;

enum TriangleInputs {
  legs,
  baseDiagonal,
  riseDiagonal,
  baseAngle,
  riseAngle,
  diagonalAngle
}

typedef LayoutTriangle = ({
  double base,
  double rise,
  double diagonal,
  double angle
});
typedef HoleLayout = ({
  double pcd,
  int holes,
  double pitch,
  double chord,
  double height
});

/// Geometry between axes. There are no fitting allowances or weld gaps here.
LayoutTriangle? layoutTriangle(
    TriangleInputs inputs, double first, double second) {
  if (!first.isFinite || !second.isFinite || first <= 0 || second <= 0) {
    return null;
  }
  final useAngle = inputs == TriangleInputs.baseAngle ||
      inputs == TriangleInputs.riseAngle ||
      inputs == TriangleInputs.diagonalAngle;
  if (useAngle && second >= 90) return null;
  if ((inputs == TriangleInputs.baseDiagonal ||
          inputs == TriangleInputs.riseDiagonal) &&
      second <= first) {
    return null;
  }
  final rad = second * math.pi / 180;
  final (a, b) = switch (inputs) {
    TriangleInputs.legs => (first, second),
    TriangleInputs.riseAngle => (first / math.tan(rad), first),
    TriangleInputs.riseDiagonal => (
        math.sqrt((second - first) * (second + first)),
        first
      ),
    TriangleInputs.baseAngle => (first, first * math.tan(rad)),
    TriangleInputs.diagonalAngle => (
        first * math.cos(rad),
        first * math.sin(rad)
      ),
    TriangleInputs.baseDiagonal => (
        first,
        math.sqrt((second - first) * (second + first))
      ),
  };
  final diagonal = math.sqrt(a * a + b * b);
  final angle = math.atan2(b, a) * 180 / math.pi;
  if (![a, b, diagonal, angle].every((v) => v.isFinite && v > 0) ||
      angle >= 90) {
    return null;
  }
  return (base: a, rise: b, diagonal: diagonal, angle: angle);
}

/// Two adjacent holes straddle the vertical centre line. The straight
/// centre-to-centre distance is a chord, not a length along the rim.
HoleLayout? twoHoleLayout(double dimension, int holes,
    {bool fromChord = false}) {
  if (!dimension.isFinite || dimension <= 0 || holes < 3 || holes > 200) {
    return null;
  }
  final half = math.pi / holes;
  final pcd = fromChord ? dimension / math.sin(half) : dimension;
  if (!pcd.isFinite) return null;
  return (
    pcd: pcd,
    holes: holes,
    pitch: 360 / holes,
    chord: pcd * math.sin(half),
    height: pcd / 2 * math.cos(half)
  );
}
