import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

/// Result of lightweight skew estimation on an isometric sheet overview.
final class IsoSkewEstimate {
  const IsoSkewEstimate({
    required this.angleDeg,
    required this.confidence,
  });

  /// Estimated clockwise tilt of the sheet in degrees (positive = tilted CW,
  /// so rotate by -angleDeg to straighten). Zero when the sheet is already
  /// axis-aligned or no confident skew peak was found.
  final double angleDeg;

  /// Ratio of the dominant peak score to the median score across candidate angles.
  final double confidence;

  bool get needsDeskew => angleDeg.abs() >= 1.5;
}

/// Estimate small handheld photo tilt (within ±12°) from an RGBA overview
/// bitmap using a fast dual-axis Radon / projection-variance sweep over
/// sampled dark ink pixels.
///
/// On an isometric engineering drawing, horizontal & vertical borders,
/// title-block rules, text baselines, and vertical pipes all align sharply
/// along orthogonal X/Y projection bins at the true tilt angle θ, while ±30°
/// isometric axes sit far outside ±12°. Runs in ~5–15 ms on an overview bitmap.
IsoSkewEstimate estimateIsoSkewDegrees(
  Uint8List rgba,
  int width,
  int height, {
  double maxAngleDeg = 12.0,
  double minTriggerDeg = 1.5,
}) {
  if (width < 80 || height < 80 || rgba.length < width * height * 4) {
    return const IsoSkewEstimate(angleDeg: 0, confidence: 0);
  }

  // Sample interior [5%..95%] to avoid outer crop frames.
  final x0 = math.max(8, (width * .05).round());
  final x1 = math.min(width - 9, (width * .95).round());
  final y0 = math.max(8, (height * .05).round());
  final y1 = math.min(height - 9, (height * .95).round());
  final cx = width * .5;
  final cy = height * .5;

  double lumaAt(int x, int y) {
    final idx = (y * width + x) * 4;
    return rgba[idx] * .299 + rgba[idx + 1] * .587 + rgba[idx + 2] * .114;
  }

  // Estimate paper background luminance from interior samples.
  final stride = math.max(1, (math.max(width, height) / 700).round());
  var lumaSum = 0.0;
  var lumaCount = 0;
  for (int y = y0; y < y1; y += stride * 4) {
    for (int x = x0; x < x1; x += stride * 4) {
      final l = lumaAt(x, y);
      if (l > 40) {
        lumaSum += l;
        lumaCount++;
      }
    }
  }
  final bgLuma = lumaCount > 0 ? lumaSum / lumaCount : 240.0;
  final inkThreshold = math.max(45.0, math.min(bgLuma - 55.0, bgLuma * 0.78));

  // Collect dark ink pixels while rejecting solid dark corner-fill, desk, and
  // broad shaded regions (where all 4 neighbors 6 px away are also below
  // inkThreshold), leaving only crisp thin lines, borders, pipes, and text.
  final ptsX = <double>[];
  final ptsY = <double>[];
  for (int y = y0; y < y1; y += stride) {
    for (int x = x0; x < x1; x += stride) {
      final l = lumaAt(x, y);
      if (l >= inkThreshold) continue;
      if (lumaAt(x - 6, y) < inkThreshold &&
          lumaAt(x + 6, y) < inkThreshold &&
          lumaAt(x, y - 6) < inkThreshold &&
          lumaAt(x, y + 6) < inkThreshold) {
        continue;
      }
      ptsX.add(x - cx);
      ptsY.add(y - cy);
    }
  }
  if (ptsX.length < 150) {
    return const IsoSkewEstimate(angleDeg: 0, confidence: 0);
  }

  // Cap at ~6000 evenly-strided ink points so runtime stays <15 ms.
  final ptStep = math.max(1, ptsX.length ~/ 6000);
  final sampleCount = (ptsX.length + ptStep - 1) ~/ ptStep;
  final sx = Float64List(sampleCount);
  final sy = Float64List(sampleCount);
  var k = 0;
  for (int i = 0; i < ptsX.length && k < sampleCount; i += ptStep) {
    sx[k] = ptsX[i];
    sy[k] = ptsY[i];
    k++;
  }

  final binScale = 1.0 / math.max(1.5, stride.toDouble());
  final diag = math.sqrt(width * width + height * height);
  final numBins = (diag * binScale).ceil() + 4;
  final halfBins = numBins >> 1;
  final xBinsF = Float64List(numBins);
  final yBinsF = Float64List(numBins);
  final xBins = Int32List(numBins);
  final yBins = Int32List(numBins);

  // Coarse detector: tent-splatted squared first-difference cancels 0-deg
  // rectangular-ROI & Cartesian-grid Moire bias (conf ~16-36 on true tilt).
  double scoreAngleCoarse(double deg) {
    final rad = deg * math.pi / 180.0;
    final c = math.cos(rad) * binScale;
    final s = math.sin(rad) * binScale;
    xBinsF.fillRange(0, numBins, 0.0);
    yBinsF.fillRange(0, numBins, 0.0);
    final maxBin = numBins - 2;
    for (int i = 0; i < k; i++) {
      final px = sx[i];
      final py = sy[i];
      final fx = px * c + py * s + halfBins;
      final fy = -px * s + py * c + halfBins;
      final bx = fx.floor();
      final by = fy.floor();
      if (bx >= 0 && bx <= maxBin) {
        final wx = fx - bx;
        xBinsF[bx] += 1.0 - wx;
        xBinsF[bx + 1] += wx;
      }
      if (by >= 0 && by <= maxBin) {
        final wy = fy - by;
        yBinsF[by] += 1.0 - wy;
        yBinsF[by + 1] += wy;
      }
    }
    var score = 0.0;
    for (int i = 1; i < numBins; i++) {
      final dx = xBinsF[i] - xBinsF[i - 1];
      final dy = yBinsF[i] - yBinsF[i - 1];
      score += dx * dx + dy * dy;
    }
    return score;
  }

  // Fine localizer: crisp discrete bin energy locks onto the exact peak angle
  // within coarsePeak ±0.6° without derivative jitter.
  double scoreAngleFine(double deg) {
    final rad = deg * math.pi / 180.0;
    final c = math.cos(rad) * binScale;
    final s = math.sin(rad) * binScale;
    xBins.fillRange(0, numBins, 0);
    yBins.fillRange(0, numBins, 0);
    for (int i = 0; i < k; i++) {
      final px = sx[i];
      final py = sy[i];
      final bx = (px * c + py * s).round() + halfBins;
      final by = (-px * s + py * c).round() + halfBins;
      if (bx >= 0 && bx < numBins) xBins[bx]++;
      if (by >= 0 && by < numBins) yBins[by]++;
    }
    var score = 0.0;
    for (int i = 0; i < numBins; i++) {
      final vx = xBins[i];
      final vy = yBins[i];
      score += vx * vx + vy * vy;
    }
    return score;
  }

  // 1. Coarse sweep over [-maxAngleDeg, +maxAngleDeg] at 0.5° step.
  const coarseStep = 0.5;
  final coarseAngles = <double>[];
  final coarseScores = <double>[];
  var bestIdx = 0;
  var bestScore = -1.0;
  for (double a = -maxAngleDeg; a <= maxAngleDeg + 1e-6; a += coarseStep) {
    final sc = scoreAngleCoarse(a);
    if (sc > bestScore) {
      bestScore = sc;
      bestIdx = coarseScores.length;
    }
    coarseAngles.add(a);
    coarseScores.add(sc);
  }

  final sorted = List<double>.of(coarseScores)..sort();
  final median = sorted[sorted.length ~/ 2];
  if (median <= 0) {
    return const IsoSkewEstimate(angleDeg: 0, confidence: 0);
  }
  final coarsePeak = coarseAngles[bestIdx];

  // 2. Fine sweep around coarsePeak ±0.6° at 0.1° step.
  var fineBestAngle = coarsePeak;
  var fineBestScore = -1.0;
  for (double a = coarsePeak - 0.6; a <= coarsePeak + 0.6 + 1e-6; a += 0.1) {
    if (a.abs() > maxAngleDeg) continue;
    final sc = scoreAngleFine(a);
    if (sc > fineBestScore) {
      fineBestScore = sc;
      fineBestAngle = a;
    }
  }

  final peakCoarse = math.max(bestScore, scoreAngleCoarse(fineBestAngle));
  final confidence = peakCoarse / median;
  // Guard against false positives on already-upright (0/90/180/270) sheets.
  if (fineBestAngle.abs() < minTriggerDeg || fineBestAngle.abs() > maxAngleDeg) {
    return IsoSkewEstimate(angleDeg: 0, confidence: confidence);
  }
  final zeroScore = scoreAngleCoarse(0.0);
  if (confidence < 1.35 || peakCoarse < zeroScore * 1.2) {
    return IsoSkewEstimate(angleDeg: 0, confidence: confidence);
  }

  return IsoSkewEstimate(angleDeg: fineBestAngle, confidence: confidence);
}

/// Geometry helper for mapping normalized [0..1] coordinates between the
/// original tilted image (width [origW], height [origH]) and the deskewed
/// canvas (width [deskewW], height [deskewH]) rotated by [-angleRad].
final class IsoDeskewTransform {
  IsoDeskewTransform({
    required this.origW,
    required this.origH,
    required this.angleDeg,
  })  : angleRad = angleDeg * math.pi / 180.0,
        _cos = math.cos(angleDeg * math.pi / 180.0),
        _sin = math.sin(angleDeg * math.pi / 180.0) {
    // Keep the original frame dimensions when rotating around center so
    // rotated-photo corner fill is pushed outside the frame rather than
    // creating interior black wedges that confuse detail window detection.
    deskewW = origW;
    deskewH = origH;
  }

  final int origW;
  final int origH;
  final double angleDeg;
  final double angleRad;
  final double _cos;
  final double _sin;
  late final int deskewW;
  late final int deskewH;

  /// Map a normalized point from the deskewed canvas back to the original
  /// tilted image's normalized [0..1] coordinates.
  Offset unskewNorm(Offset p) {
    final dx = p.dx * deskewW - deskewW / 2.0;
    final dy = p.dy * deskewH - deskewH / 2.0;
    // Deskew rotated by -angleRad, so inverse rotates by +angleRad.
    final ox = origW / 2.0 + dx * _cos - dy * _sin;
    final oy = origH / 2.0 + dx * _sin + dy * _cos;
    return Offset(
      (ox / origW).clamp(0.0, 1.0),
      (oy / origH).clamp(0.0, 1.0),
    );
  }

  /// Map a normalized Rect from the deskewed canvas back to the original
  /// tilted image's normalized [0..1] coordinates.
  Rect unskewRect(Rect r) {
    final c = unskewNorm(r.center);
    final w = (r.width * deskewW / origW).clamp(1e-4, 1.0);
    final h = (r.height * deskewH / origH).clamp(1e-4, 1.0);
    final halfW = w / 2.0;
    final halfH = h / 2.0;
    return Rect.fromLTRB(
      (c.dx - halfW).clamp(0.0, 1.0),
      (c.dy - halfH).clamp(0.0, 1.0),
      (c.dx + halfW).clamp(0.0, 1.0),
      (c.dy + halfH).clamp(0.0, 1.0),
    );
  }
}
