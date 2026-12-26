import 'dart:math' as math;
import 'dart:typed_data';

/// Adaptive background illumination & contrast normalization for real-world
/// construction-site camera photos (uneven hand/body shadows, dim warm paper,
/// low-contrast faint ink).
///
/// Clean scanned PDFs and bright uniform sheets are detected in ~3 ms on the
/// overview bitmap and bypassed completely (returning null from
/// [analyzeIsoPhotoLighting]) with zero pixel changes and zero overhead.
final class IsoPhotoNormalization {
  const IsoPhotoNormalization({
    required this.cols,
    required this.rows,
    required this.bgGrid,
    required this.lo,
    required this.hi,
    required this.bgLow,
    required this.bgHigh,
    required this.inkLevel,
  });

  final int cols;
  final int rows;

  /// Smoothed local paper background luminance (0..255) on a [cols] x [rows] grid.
  final Float32List bgGrid;

  /// Ratio-space black point (maps to 0).
  final double lo;

  /// Ratio-space white point (maps to 255).
  final double hi;

  /// Diagnostic metrics from the overview analysis.
  final double bgLow;
  final double bgHigh;
  final double inkLevel;

  /// Sample the smoothed local background luminance at normalized coordinates
  /// [nx], [ny] in [0, 1].
  double sampleBackground(double nx, double ny) {
    final fx = (nx.clamp(0.0, 1.0) * cols - 0.5).clamp(0.0, cols - 1.0);
    final fy = (ny.clamp(0.0, 1.0) * rows - 0.5).clamp(0.0, rows - 1.0);
    final x0 = fx.floor();
    final y0 = fy.floor();
    final x1 = math.min(x0 + 1, cols - 1);
    final y1 = math.min(y0 + 1, rows - 1);
    final wx = fx - x0;
    final wy = fy - y0;
    final i00 = y0 * cols + x0;
    final i10 = y0 * cols + x1;
    final i01 = y1 * cols + x0;
    final i11 = y1 * cols + x1;
    final top = bgGrid[i00] + (bgGrid[i10] - bgGrid[i00]) * wx;
    final bot = bgGrid[i01] + (bgGrid[i11] - bgGrid[i01]) * wx;
    return top + (bot - top) * wy;
  }

  /// Flatten uneven illumination and stretch ink contrast in-place on an
  /// RGBA8888 buffer of size [width] x [height]. Works at any resolution
  /// (overview or full-resolution detail decode) because the background map is
  /// addressed in normalized [0, 1] coordinates.
  void applyRgba(Uint8List rgba, int width, int height) {
    if (width <= 0 || height <= 0 || rgba.length < width * height * 4) return;
    final invSpan = 255.0 / math.max(hi - lo, 0.05);

    // Precompute X grid indices and blend weights once.
    final x0s = Int32List(width);
    final x1s = Int32List(width);
    final wxs = Float32List(width);
    final invW = width > 1 ? 1.0 / (width - 1) : 0.0;
    final maxCol = cols - 1.0;
    for (int x = 0; x < width; x++) {
      final fx = (x * invW * cols - 0.5).clamp(0.0, maxCol);
      final x0 = fx.floor();
      x0s[x] = x0;
      x1s[x] = x0 + 1 < cols ? x0 + 1 : x0;
      wxs[x] = fx - x0;
    }

    final invH = height > 1 ? 1.0 / (height - 1) : 0.0;
    final maxRow = rows - 1.0;
    final rowInvBg = Float32List(width);

    for (int y = 0; y < height; y++) {
      final fy = (y * invH * rows - 0.5).clamp(0.0, maxRow);
      final y0 = fy.floor();
      final y1 = y0 + 1 < rows ? y0 + 1 : y0;
      final wy = fy - y0;
      final row0 = y0 * cols;
      final row1 = y1 * cols;

      for (int x = 0; x < width; x++) {
        final gx0 = x0s[x];
        final gx1 = x1s[x];
        final wx = wxs[x];
        final b00 = bgGrid[row0 + gx0];
        final b10 = bgGrid[row0 + gx1];
        final b01 = bgGrid[row1 + gx0];
        final b11 = bgGrid[row1 + gx1];
        final top = b00 + (b10 - b00) * wx;
        final bot = b01 + (b11 - b01) * wx;
        final bg = top + (bot - top) * wy;
        rowInvBg[x] = 1.0 / (bg > 20.0 ? bg : 20.0);
      }

      var idx = y * width * 4;
      for (int x = 0; x < width; x++) {
        final lum = (77 * rgba[idx] + 150 * rgba[idx + 1] + 29 * rgba[idx + 2]) >> 8;
        final ratio = lum * rowInvBg[x];
        var v = ((ratio - lo) * invSpan).round();
        if (v < 0) {
          v = 0;
        } else if (v > 255) {
          v = 255;
        }
        rgba[idx] = v;
        rgba[idx + 1] = v;
        rgba[idx + 2] = v;
        rgba[idx + 3] = 255;
        idx += 4;
      }
    }
  }
}

/// Inspect [rgba] (width x height, RGBA8888) and return an
/// [IsoPhotoNormalization] plan only when the sheet exhibits uneven lighting
/// (shadows/vignette) or dim/low-contrast paper.
///
/// Returns null for clean, bright, uniformly lit sheets so they pass through
/// untouched.
IsoPhotoNormalization? analyzeIsoPhotoLighting(
  Uint8List rgba,
  int width,
  int height, {
  int cols = 24,
  int rows = 18,
}) {
  if (width < 64 || height < 64 || rgba.length < width * height * 4) {
    return null;
  }

  // Subsample to ~280px on the long edge so analysis stays within ~2-5 ms.
  final step = math.max(1, (math.max(width, height) / 280).floor());
  final globalHist = Int32List(256);
  final cellHist = Int32List(64);
  final rawBg = Float32List(cols * rows);
  var totalSamples = 0;

  for (int gy = 0; gy < rows; gy++) {
    final yStart = (gy * height) ~/ rows;
    final yEnd = ((gy + 1) * height) ~/ rows;
    for (int gx = 0; gx < cols; gx++) {
      final xStart = (gx * width) ~/ cols;
      final xEnd = ((gx + 1) * width) ~/ cols;
      cellHist.fillRange(0, 64, 0);
      var count = 0;
      final isInteriorCell =
          gx >= 2 && gx < cols - 2 && gy >= 2 && gy < rows - 2;
      for (int y = yStart; y < yEnd; y += step) {
        final rowOff = y * width * 4;
        for (int x = xStart; x < xEnd; x += step) {
          final i = rowOff + x * 4;
          final lum = (77 * rgba[i] + 150 * rgba[i + 1] + 29 * rgba[i + 2]) >> 8;
          if (isInteriorCell) {
            globalHist[lum]++;
            totalSamples++;
          }
          cellHist[lum >> 2]++;
          count++;
        }
      }
      if (count == 0) {
        rawBg[gy * cols + gx] = 255.0;
        continue;
      }
      // 88th percentile luminance = local paper background, ignoring dark ink.
      final target = (count * 0.88).floor();
      var acc = 0;
      var bin = 63;
      for (int b = 0; b < 64; b++) {
        acc += cellHist[b];
        if (acc >= target) {
          bin = b;
          break;
        }
      }
      rawBg[gy * cols + gx] = (bin * 4 + 2).toDouble();
    }
  }

  if (totalSamples < 64) return null;

  int globalPercentile(double q) {
    final target = (totalSamples * q).floor().clamp(0, totalSamples - 1);
    var acc = 0;
    for (int b = 0; b < 256; b++) {
      acc += globalHist[b];
      if (acc > target) return b;
    }
    return 255;
  }

  final globalPaper = globalPercentile(0.90).toDouble();
  // Engineering sheets are >98% white paper; use the 0.05th percentile so
  // thin linework & text cores (not anti-aliased halos) define the ink level.
  final globalInk = globalPercentile(0.0005).toDouble();
  if (globalPaper < 30.0) return null;

  // Reject dark non-paper border/corner tiles (rotated black corners or dark
  // workbench edges) so they never bleed downward into paper illumination.
  final rawInterior = <double>[];
  for (int gy = 2; gy < rows - 2; gy++) {
    for (int gx = 2; gx < cols - 2; gx++) {
      rawInterior.add(rawBg[gy * cols + gx]);
    }
  }
  rawInterior.sort();
  final interiorMedianBg = rawInterior.isEmpty
      ? globalPaper
      : rawInterior[rawInterior.length ~/ 2];
  final validTileFloor = math.max(24.0, interiorMedianBg * 0.45);

  // Smooth the coarse background grid with a 3x3 Gaussian-like kernel so there
  // are zero block boundaries when interpolating across pixels.
  final bgGrid = Float32List(cols * rows);
  for (int gy = 0; gy < rows; gy++) {
    for (int gx = 0; gx < cols; gx++) {
      final centerVal = rawBg[gy * cols + gx];
      final centerValid = centerVal >= validTileFloor;
      var sum = 0.0;
      var wSum = 0.0;
      for (int dy = -1; dy <= 1; dy++) {
        final ny = gy + dy;
        if (ny < 0 || ny >= rows) continue;
        for (int dx = -1; dx <= 1; dx++) {
          final nx = gx + dx;
          if (nx < 0 || nx >= cols) continue;
          final val = rawBg[ny * cols + nx];
          if (val < validTileFloor) continue;
          // Edge-preserving bilateral guard: smooth gradual shadows without
          // bleeding bright white canvas corners into shadowed paper edges.
          if (centerValid && (val - centerVal).abs() > 40.0) continue;
          final wt = (dx == 0 && dy == 0)
              ? 4.0
              : (dx == 0 || dy == 0)
                  ? 2.0
                  : 1.0;
          sum += val * wt;
          wSum += wt;
        }
      }
      bgGrid[gy * cols + gx] = wSum > 0
          ? math.max(24.0, sum / wSum)
          : math.max(24.0, interiorMedianBg);
    }
  }

  // Evaluate background uniformity on interior tiles (ignoring thin dark borders).
  final interior = <double>[];
  for (int gy = 1; gy < rows - 1; gy++) {
    for (int gx = 1; gx < cols - 1; gx++) {
      interior.add(bgGrid[gy * cols + gx]);
    }
  }
  interior.sort();
  final bgLow = interior[(interior.length * 0.05).floor()];
  final bgHigh = interior[(interior.length * 0.95).floor()];
  final bgSpread = bgHigh - bgLow;
  final contrast = globalPaper - globalInk;

  // Clean-sheet fast bypass: bright uniform paper + dark crisp ink.
  if (bgLow >= 225.0 &&
      bgSpread <= 24.0 &&
      globalInk <= 55.0 &&
      contrast >= 180.0) {
    return null;
  }

  // Calibrate ratio-space [lo, hi] contrast stretch on the same subsampled grid.
  final ratioHist = Int32List(256);
  var ratioCount = 0;
  final invW = width > 1 ? 1.0 / (width - 1) : 0.0;
  final invH = height > 1 ? 1.0 / (height - 1) : 0.0;
  final maxCol = cols - 1.0;
  final maxRow = rows - 1.0;

  // Skip only dark non-paper border/corner tiles (and their immediate
  // neighbors when dark corners exist) so rotated black corners or dark desk
  // edges never pull blackRatio to 0 on dim photos, while unrotated sheets
  // keep full-frame ink calibration.
  final hasDarkCorner = rawBg.any((v) => v < validTileFloor);
  final rxStart = hasDarkCorner ? (width * 0.08).floor() : 0;
  final rxEnd = hasDarkCorner ? (width * 0.92).ceil() : width;
  final ryStart = hasDarkCorner ? (height * 0.08).floor() : 0;
  final ryEnd = hasDarkCorner ? (height * 0.92).ceil() : height;
  for (int y = ryStart; y < ryEnd; y += step) {
    final fy = (y * invH * rows - 0.5).clamp(0.0, maxRow);
    final y0 = fy.floor();
    final y1 = y0 + 1 < rows ? y0 + 1 : y0;
    final wy = fy - y0;
    final row0 = y0 * cols;
    final row1 = y1 * cols;
    final rowOff = y * width * 4;
    final cellY = ((y * rows) ~/ height).clamp(0, rows - 1);
    for (int x = rxStart; x < rxEnd; x += step) {
      final cellX = ((x * cols) ~/ width).clamp(0, cols - 1);
      if (rawBg[cellY * cols + cellX] < validTileFloor) continue;
      final fx = (x * invW * cols - 0.5).clamp(0.0, maxCol);
      final x0 = fx.floor();
      final x1 = x0 + 1 < cols ? x0 + 1 : x0;
      final wx = fx - x0;
      final top = bgGrid[row0 + x0] + (bgGrid[row0 + x1] - bgGrid[row0 + x0]) * wx;
      final bot = bgGrid[row1 + x0] + (bgGrid[row1 + x1] - bgGrid[row1 + x0]) * wx;
      final bg = top + (bot - top) * wy;
      final i = rowOff + x * 4;
      final lum = (77 * rgba[i] + 150 * rgba[i + 1] + 29 * rgba[i + 2]) >> 8;
      final ratio = lum / (bg > 20.0 ? bg : 20.0);
      final bin = (ratio * 212.0).round().clamp(0, 255);
      ratioHist[bin]++;
      ratioCount++;
    }
  }

  double ratioPercentile(double q) {
    final target = (ratioCount * q).floor().clamp(0, ratioCount - 1);
    var acc = 0;
    for (int b = 0; b < 256; b++) {
      acc += ratioHist[b];
      if (acc > target) return b / 212.0;
    }
    return 1.0;
  }

  final whiteRatio = ratioPercentile(0.90).clamp(0.70, 1.08);
  final blackRatio = ratioPercentile(0.0005).clamp(0.0, whiteRatio - 0.05);
  final span = whiteRatio - blackRatio;
  final double lo;
  final double hi;
  if (span < 0.08) {
    lo = math.max(0.0, whiteRatio - 0.50);
    hi = whiteRatio;
  } else if (blackRatio <= 0.18) {
    // Pure uneven-lighting / shadow case: ink is already dark in ratio space,
    // so keep lo=0 to preserve thin anti-aliased arrowheads and digits.
    lo = 0.0;
    hi = (whiteRatio - 0.02 * span).clamp(0.20, 1.02);
  } else {
    // Low-contrast / dim faint-ink case: stretch ink back to crisp dark while
    // leaving headroom for anti-aliased stroke edges.
    lo = (blackRatio - 0.12 * span).clamp(0.0, whiteRatio - 0.18);
    hi = (whiteRatio - 0.03 * span).clamp(lo + 0.15, 1.02);
  }

  return IsoPhotoNormalization(
    cols: cols,
    rows: rows,
    bgGrid: bgGrid,
    lo: lo,
    hi: hi,
    bgLow: bgLow,
    bgHigh: bgHigh,
    inkLevel: globalInk,
  );
}
