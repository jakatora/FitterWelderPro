part of 'iso_dimension_dots.dart';

// Find continuous thin strokes in both image axes. A stroke can qualify
// only if it terminates in two opposing heads, both extension lines and
// one continuous heavy pipe. Work in pixels until the final projection.
void _arrowDimensions(
  Uint8List mask,
  int w,
  int h,
  bool Function(Offset) dark,
  List<Offset> dots,
  List<IsoDotLine> lines,
  Map<IsoDotLine, IsoDotLine> pipes,
  Map<IsoDotLine, _PrintGap>? breaks,
  Set<IsoDotLine> compact,
  Map<IsoDotLine, IsoDotLine>? drops,
  [Map<IsoDotLine, IsoDotLine>? chainPipes,]
) {
  final visited = <IsoDotLine>[];
  final arms = <IsoDotLine>[];
  final small = <IsoDotLine>[];
  final whole = <IsoDotLine>[];
  final contacts = <IsoDotLine>[];
  final shafts = <IsoDotLine>[];
  _traceArrows(mask, w, h, dark, dots, lines, pipes, breaks, visited, arms,
      small, whole, 16, contacts, shafts);
  if (breaks == null) return;
  // A label towards a tip can leave too little shaft for the normal
  // five samples. Reuse visited strokes and only add short, single heads.
  if (arms.any((arm) => (arm.b - arm.a).distance >= 100)) {
    _traceArrows(mask, w, h, dark, dots, lines, pipes, breaks, visited, arms,
        small, whole, 9);
  }
  _joinArrowArms(arms, dots, w, h, dark, breaks);
  _joinCompactArms(
      [...arms, ...small], whole, contacts, dots, w, h, dark, breaks, compact);
  _recoverCompactPair(shafts, dots, w, h, dark, breaks, compact);
  if (drops != null) {
    _headerDrops(shafts, w, h, dark, breaks, compact, drops);
  }
  if (chainPipes != null) {
    _valveChainDimensions(shafts, dots, w, h, dark, breaks, compact, chainPipes);
  }
}

void _traceArrows(
    Uint8List mask,
    int w,
    int h,
    bool Function(Offset) dark,
    List<Offset> dots,
    List<IsoDotLine> lines,
    Map<IsoDotLine, IsoDotLine> pipes,
    Map<IsoDotLine, _PrintGap>? breaks,
    List<IsoDotLine> visited,
    List<IsoDotLine> arms,
    List<IsoDotLine> small,
    List<IsoDotLine> whole,
    int step,
    [List<IsoDotLine>? contacts, List<IsoDotLine>? shafts]) {
  Offset unit(Offset p) => Offset(p.dx / w, p.dy / h);
  Offset px(Offset p) => Offset(p.dx * w, p.dy * h);
  final short = step < 16;
  search:
  for (final swap in [false, true]) {
    final width = swap ? h : w, height = swap ? w : h;
    final dx = swap ? w : 1, dy = swap ? 1 : w;
    Offset point(double x, double y) => swap ? Offset(y, x) : Offset(x, y);
    bool ink(int x, int y) =>
        y >= 0 && y < height && mask[x * dx + y * dy] != 0;
    // The thin centre can cross other strokes. Keep the current heading
    // at a crossing, refining it only on a clean, narrow section.
    double? centre(int x, double y) {
      final cy = y.round();
      var k = cy;
      if (!ink(x, k)) {
        if (ink(x, k - 1)) {
          k--;
        } else if (ink(x, k + 1)) {
          k++;
        } else {
          return null;
        }
      }
      var lo = k, hi = k;
      while (lo > k - 4 && ink(x, lo - 1)) {
        lo--;
      }
      while (hi < k + 4 && ink(x, hi + 1)) {
        hi++;
      }
      if (hi - lo >= 4) return y;
      final mid = (lo + hi) * .5;
      return (mid - y).abs() <= 1.5 ? mid : y;
    }

    final run = step * 4;
    int attempts = 0;
    for (int x = 0; x + run < width; x += step) {
      for (int y = 0; y < height; y++) {
        if (!ink(x, y)) continue;
        final start = y;
        while (y + 1 < height && ink(x, y + 1)) {
          y++;
        }
        if (y - start >= 4) continue;
        final y0 = (start + y) * .5;
        for (int z = math.max(0, y - step - 1);
            z <= math.min(height - 1, y + step + 1);
            z++) {
          if (!ink(x + step, z)) continue;
          final first = z;
          while (z + 1 < height && ink(x + step, z + 1)) {
            z++;
          }
          if (z - first >= 4) continue;
          if (++attempts > 30000) break search;
          double slope = ((first + z) * .5 - y0) / step;
          bool aligned = true;
          for (int offset = step * 2; offset <= run; offset += step) {
            final mid = centre(x + offset, y0 + slope * offset);
            if (mid == null) {
              aligned = false;
              break;
            }
            slope = (mid - y0) / offset;
          }
          if (!aligned || slope.abs() > 1.03) continue;
          final seed = point(x.toDouble(), y0);
          final next = point((x + run).toDouble(), y0 + run * slope);
          bool covered(IsoDotLine line) {
            final d = line.b - line.a;
            bool on(Offset p) {
              final v = p - line.a;
              final t = (v.dx * d.dx + v.dy * d.dy) / d.distanceSquared;
              return t >= -.02 &&
                  t <= 1.02 &&
                  (line.a + d * t - p).distanceSquared <= 4;
            }

            return on(seed) && on(next);
          }

          if (visited.any(covered)) continue;
          if (visited.length >= 320) break search;
          Offset walk(int sign) {
            final base = sign < 0 ? x + run : x;
            final baseY = sign < 0 ? y0 + run * slope : y0;
            var m = slope;
            var end = sign < 0 ? x : x + run;
            for (int i = end + sign; i >= 0 && i < width; i += sign) {
              final distance = i - base;
              final mid = centre(i, baseY + m * distance);
              if (mid == null) {
                if ((i - end).abs() > 3) break;
                continue;
              }
              end = i;
              m += (mid - (baseY + m * distance)) / distance * .14;
            }
            return point(end.toDouble(), baseY + (end - base) * m);
          }

          var a = walk(-1), b = walk(1);
          final length = (b - a).distance;
          if (short && (length < 48 || length > 120)) continue;
          visited.add((a: a, b: b));
          if (length < (short ? 48 : 75)) continue;
          // Refit to the shaft alone. The tapered ink of the head can
          // pull a running centre off-axis, especially on tilted photos.
          final left = swap ? a.dy : a.dx, right = swap ? b.dy : b.dx;
          final low = swap ? a.dx : a.dy, high = swap ? b.dx : b.dy;
          double sumT = 0, sumTT = 0, sumY = 0, sumTY = 0;
          int count = 0;
          for (int k = 0; k < 40; k++) {
            final index =
                (left + (right - left) * (.18 + .64 * k / 39)).round();
            final t = (index - left) / (right - left) - .5;
            final mid = centre(index, (low + high) * .5 + (high - low) * t);
            if (mid == null) continue;
            count++;
            sumT += t;
            sumTT += t * t;
            sumY += mid;
            sumTY += t * mid;
          }
          if (count < 36) continue;
          final rise =
              (count * sumTY - sumT * sumY) / (count * sumTT - sumT * sumT);
          final avg = (sumY - rise * sumT) / count;
          a = point(left, avg - rise * .5);
          b = point(right, avg + rise * .5);
          final d = b - a;
          final u = d / d.distance, n = Offset(-u.dy, u.dx);
          if (breaks != null) shafts?.add((a: a, b: b));
          final firstHead = _arrowHead(a, u, dark),
              lastHead = _arrowHead(b, -u, dark);
          if (!firstHead || !lastHead) {
            if (contacts != null && contacts.length < 80 && length >= 125) {
              if (!firstHead && _contactHead(a, u, dark)) {
                contacts.add((a: a, b: b));
              }
              if (!lastHead && _contactHead(b, -u, dark)) {
                contacts.add((a: b, b: a));
              }
            }
            if (breaks != null && firstHead != lastHead && arms.length < 160) {
              arms.add(firstHead ? (a: a, b: b) : (a: b, b: a));
            } else if (breaks != null &&
                !short &&
                length >= 125 &&
                small.length < 80) {
              final first = _compactHead(a, u, dark);
              final last = _compactHead(b, -u, dark);
              if (first && last && length >= 230 && whole.length < 40) {
                whole.add((a: a, b: b));
              } else if (first != last) {
                small.add(first ? (a: a, b: b) : (a: b, b: a));
              }
            }
            // An oblique extension can cross the tip at a shared elbow.
            // Recover only continuous shafts, still requiring two heads,
            // both witnesses, no intermediate joint and one solid pipe.
            if (short ||
                (!firstHead && !_filledTip(a, u, dark)) ||
                (!lastHead && !_filledTip(b, -u, dark))) {
              continue;
            }
          } else if (!short &&
              breaks != null &&
              length >= 230 &&
              whole.length < 40) {
            // A narrow gap can fool the walker into crossing the digits.
            whole.add((a: a, b: b));
          }
          if (short || _jointBetween(dots, a, b, 0)) continue;
          // Five seed samples are not proof of a solid dimension line.
          var missing = 0, heavy = 0;
          for (int k = 0; k < 50; k++) {
            final p = a + d * (.22 + .56 * k / 49);
            if (!dark(p) && !dark(p + n) && !dark(p - n)) missing++;
            if (dark(p + n * 3) && dark(p - n * 3)) heavy++;
          }
          if (missing > 2 || heavy > 7) continue;
          final line = (a: unit(a), b: unit(b));
          final pipe = _followExtensions(line, w, h, dark);
          if (pipe == null) continue;
          // A filled arrow base may also pass the circular-dot detector.
          // Keep the true tips, otherwise OCR sees two competing spans.
          bool duplicate(IsoDotLine old) {
            final p = px(old.a), q = px(old.b);
            bool same(Offset l, Offset r) {
              bool end(Offset v) =>
                  v.distance < 27 && (v.dx * n.dx + v.dy * n.dy).abs() < 3;
              return end(l - a) && end(r - b);
            }

            return same(p, q) || same(q, p);
          }

          lines.removeWhere(duplicate);
          pipes.removeWhere((old, _) => duplicate(old));
          lines.add(line);
          pipes[line] = pipe;
          if (lines.length >= 180) break search;
        }
      }
    }
  }
}

// A dimension can be split around the printed value. Match only two
// inward arms on one axis. Work in raster pixels so the same tolerances
// apply to vertical and oblique lettering on a non-square photograph.
void _joinArrowArms(
  List<IsoDotLine> arms,
  List<Offset> dots,
  int w,
  int h,
  bool Function(Offset) dark,
  Map<IsoDotLine, _PrintGap> breaks,
) {
  Offset unit(Offset p) => Offset(p.dx / w, p.dy / h);
  for (int i = 0; i < arms.length; i++) {
    final left = arms[i], a = left.a;
    final dl = left.b - a;
    for (int j = i + 1; j < arms.length; j++) {
      if (breaks.length >= 40) return;
      final right = arms[j], b = right.a;
      final dr = right.b - b;
      final d = b - a;
      if ((dl.distance - dr.distance).abs() > d.distance * .44 + 4) continue;
      final gap = d.distance - dl.distance - dr.distance;
      if (gap < 28 || gap > 224) continue;
      final u = d / d.distance;
      if ((dl - u * dl.distance).distance > 2.5 ||
          (dr + u * dr.distance).distance > 2.5) {
        continue;
      }
      final label = _numberGap(a, b, dark, arrow: true);
      if (label == null || (label.halfWidth * 2 - gap).abs() > 9) continue;
      if (_jointBetween(dots, a, b, label.halfWidth, label.shift)) continue;
      // The shared gap pipeline rejects degree signs, verifies the two
      // witnesses and only promotes this candidate after a centred OCR hit.
      breaks[(a: unit(a), b: unit(b))] = label;
    }
  }
}

bool _jointBetween(List<Offset> dots, Offset a, Offset b, double half,
    [double shift = 0]) {
  final d = b - a, u = d / d.distance, n = Offset(-u.dy, u.dx);
  return dots.any((p) {
    final v = p - a;
    final t = v.dx * u.dx + v.dy * u.dy;
    return t > 27 &&
        t < d.distance - 27 &&
        (half == 0 || (t - d.distance * .5 - shift).abs() > half) &&
        (v.dx * n.dx + v.dy * n.dy).abs() < 4;
  });
}

// Measure only solid ink touching the shaft. A slanted extension can
// darken pixels farther out without belonging to the arrowhead. Require
// widening on both sides followed by a clean step down to the thin line.
bool _filledTip(Offset tip, Offset inward, bool Function(Offset) dark) {
  final normal = Offset(-inward.dy, inward.dx);
  int radius(int depth, Offset side) {
    final p = tip + inward * depth.toDouble();
    if (!dark(p)) {
      // A faint one-pixel shaft can rasterize on the adjacent row.
      if (depth >= 18 && (dark(p + normal) || dark(p - normal))) return 0;
      return -1;
    }
    var n = 0;
    while (n < 6 && dark(p + side * (n + 1).toDouble())) {
      n++;
    }
    return n;
  }

  for (final side in [normal, -normal]) {
    var narrow = 0, wide = 0, last = 0;
    for (var k = 6; k <= 27; k++) {
      final r = radius(k, side);
      if (r < 0 || r >= 6) return false;
      if (k <= 9 && r <= 2) narrow++;
      if (k >= 10 && r >= 3) {
        wide++;
        last = k;
      }
    }
    if (narrow < 3 ||
        wide < 3 ||
        last < 13 ||
        last > 22 ||
        radius(last + 2, side) > 1 ||
        radius(last + 3, side) > 1) {
      return false;
    }
  }
  return true;
}

// Across the shaft, the wings must widen towards the inside of the
// dimension, with clear paper after the base. Allow open or solid heads.
bool _arrowHead(Offset tip, Offset inward, bool Function(Offset) dark) {
  final n = Offset(-inward.dy, inward.dx);
  bool wing(int depth, int side, int minWidth, int maxWidth) {
    final p = tip + inward * depth.toDouble();
    for (var r = minWidth; r <= maxWidth; r++) {
      if (dark(p + n * (side * r).toDouble())) return true;
    }
    return false;
  }

  var totalWide = 0;
  for (final side in [-1, 1]) {
    var wide = 0, last = 0;
    for (int k = 7; k <= 27; k++) {
      if (wing(k, side, 3, 7)) {
        if (wing(k, side, 8, 8) && wing(k, side, 9, 9)) return false;
        wide++;
        last = k;
      }
    }
    if (last >= 27) return false;
    // On a magnified scan the transverse witness can cover the first
    // few pixels of the tip. It must narrow before the wings open up.
    if (wing(3, side, 3, 7) &&
        wing(4, side, 3, 7) &&
        (!wing(3, side, 6, 9) || wing(5, side, 3, 7))) {
      return false;
    }
    // A small oblique head may lose one outer edge to rounding.
    // Require a continuous inner wing and a wider edge on the other side.
    var inner = 0;
    for (int k = 8; k <= 14; k++) {
      if (wing(k, side, 2, 4)) inner++;
    }
    if (inner < 3 || (last > 0 && last < 10)) return false;
    totalWide += wide;
  }
  return totalWide > 0;
}
