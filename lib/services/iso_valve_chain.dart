part of 'iso_dimension_dots.dart';

// Collinear dimension chains interrupted by inline valves or fittings
// (e.g., short valve-body spans like 146 with outside labels) cause the
// stroke walker to bridge right across intermediate extension lines.
// Group collinear thin shafts, locate the parallel thick pipe and its
// shared extension-line projection, then partition the chain at every
// verified extension line. Emit only spans backed by BOTH an inline
// printed number AND a continuous solid pipe underneath (excluding valve
// body gaps whose pipe is broken by the valve symbol).
void _valveChainDimensions(
  List<IsoDotLine> shafts,
  List<Offset> dots,
  int w,
  int h,
  bool Function(Offset) dark,
  Map<IsoDotLine, _PrintGap> breaks,
  Set<IsoDotLine> compact,
  Map<IsoDotLine, IsoDotLine> chainPipes,
) {
  if (shafts.length < 2 || breaks.length >= 40) return;
  Offset unit(Offset p) => Offset(p.dx / w, p.dy / h);
  Offset px(Offset p) => Offset(p.dx * w, p.dy * h);

  // Normalize shaft directions so collinear strokes point the same way.
  final items = <({Offset a, Offset b, Offset u, double len})>[];
  for (final s in shafts) {
    final d = s.b - s.a;
    final len = d.distance;
    if (len < 40) continue;
    var u = d / len;
    var a = s.a, b = s.b;
    if (u.dx < -1e-6 || (u.dx.abs() <= 1e-6 && u.dy < 0)) {
      u = -u;
      a = s.b;
      b = s.a;
    }
    items.add((a: a, b: b, u: u, len: len));
  }
  if (items.length < 2) return;

  final used = List<bool>.filled(items.length, false);
  for (int i = 0; i < items.length; i++) {
    if (used[i]) continue;
    final seed = items[i];
    final nSeed = Offset(-seed.u.dy, seed.u.dx);
    final group = <int>[i];
    for (int j = i + 1; j < items.length; j++) {
      if (used[j]) continue;
      final other = items[j];
      if ((seed.u.dx * other.u.dx + seed.u.dy * other.u.dy) < .998) continue;
      final da = ((other.a - seed.a).dx * nSeed.dx + (other.a - seed.a).dy * nSeed.dy).abs();
      final db = ((other.b - seed.a).dx * nSeed.dx + (other.b - seed.a).dy * nSeed.dy).abs();
      if (da <= 3.5 && db <= 3.5) group.add(j);
    }
    if (group.length < 2) continue;
    for (final idx in group) {
      used[idx] = true;
    }

    // Weighted least-squares axis fit across all grouped shafts.
    double sumW = 0, sumT = 0, sumY = 0, sumTT = 0, sumTY = 0;
    for (final idx in group) {
      final s = items[idx];
      for (final pt in [s.a, s.b]) {
        final rel = pt - seed.a;
        final t = rel.dx * seed.u.dx + rel.dy * seed.u.dy;
        final y = rel.dx * nSeed.dx + rel.dy * nSeed.dy;
        sumW += 1;
        sumT += t;
        sumY += y;
        sumTT += t * t;
        sumTY += t * y;
      }
    }
    final denom = sumW * sumTT - sumT * sumT;
    final slope = denom.abs() > 1e-6 ? (sumW * sumTY - sumT * sumY) / denom : 0.0;
    final intercept = (sumY - slope * sumT) / sumW;
    final origin = seed.a + nSeed * intercept;
    final rawU = seed.u + nSeed * slope;
    final u = rawU / rawU.distance;
    final normal = Offset(-u.dy, u.dx);
    final segs = <({double t0, double t1})>[];
    for (final idx in group) {
      final s = items[idx];
      final t0 = (s.a - origin).dx * u.dx + (s.a - origin).dy * u.dy;
      final t1 = (s.b - origin).dx * u.dx + (s.b - origin).dy * u.dy;
      segs.add(t0 <= t1 ? (t0: t0, t1: t1) : (t0: t1, t1: t0));
    }
    segs.sort((a, b) => a.t0.compareTo(b.t0));

    // Split into connected sub-chains separated by at most 140 px (inline digits).
    final chains = <({double minT, double maxT, int count})>[];
    var curMin = segs.first.t0, curMax = segs.first.t1;
    var curCount = 1;
    for (int k = 1; k < segs.length; k++) {
      if (segs[k].t0 - curMax <= 140) {
        if (segs[k].t1 > curMax) curMax = segs[k].t1;
        curCount++;
      } else {
        if (curCount >= 2) chains.add((minT: curMin, maxT: curMax, count: curCount));
        curMin = segs[k].t0;
        curMax = segs[k].t1;
        curCount = 1;
      }
    }
    if (curCount >= 2) chains.add((minT: curMin, maxT: curMax, count: curCount));

    for (final chain in chains) {
      if (breaks.length >= 40) return;
      if (chain.maxT - chain.minT < 220) continue;
      // Extend scan range past outer inline digits to reach terminal elbow witnesses.
      final scanMin = chain.minT - 380;
      final scanMax = chain.maxT + 380;

      // Locate parallel thick pipe band on either side of the dimension chain.
      for (final sign in [-1.0, 1.0]) {
        final across = normal * sign;
        bool thickAt(Offset p) =>
            dark(p) && dark(p + across) && dark(p - across) &&
            (dark(p + across * 2) || dark(p - across * 2));

        int bestDepth = -1;
        int bestPipeHits = 0;
        for (int d = 22; d <= 145; d += 2) {
          var hits = 0;
          const samples = 48;
          for (int k = 0; k < samples; k++) {
            final t = chain.minT + (chain.maxT - chain.minT) * (k / (samples - 1));
            final p = origin + u * t + across * d.toDouble();
            if (thickAt(p)) hits++;
          }
          if (hits > bestPipeHits) {
            bestPipeHits = hits;
            bestDepth = d;
          }
        }
        if (bestDepth < 0 || bestPipeHits < 20) continue;

        // Refine exact depth center within +-4 px.
        var depthSum = 0.0;
        var depthCount = 0;
        for (int d = bestDepth - 4; d <= bestDepth + 4; d++) {
          var hits = 0;
          for (int k = 0; k < 32; k++) {
            final t = chain.minT + (chain.maxT - chain.minT) * (k / 31);
            if (thickAt(origin + u * t + across * d.toDouble())) hits++;
          }
          if (hits >= bestPipeHits * .45) {
            depthSum += d;
            depthCount++;
          }
        }
        final depth = depthCount > 0 ? depthSum / depthCount : bestDepth.toDouble();

        // Check if a thin extension line runs from dim(t) along v toward the pipe.
        bool hasExtension(double t, Offset v) {
          final base = origin + u * t;
          if (base.dx < 6 || base.dx >= w - 6 || base.dy < 6 || base.dy >= h - 6) {
            return false;
          }
          // Must also have dimension-line ink near the intersection.
          var onDim = false;
          for (int s = -6; s <= 6; s++) {
            final p = base + u * s.toDouble();
            if (dark(p) || dark(p + across) || dark(p - across)) {
              onDim = true;
              break;
            }
          }
          if (!onDim) return false;
          var hits = 0;
          var wide = 0;
          const steps = 16;
          for (int k = 0; k < steps; k++) {
            final frac = .10 + .58 * k / (steps - 1);
            final p = base + v * frac;
            if (dark(p) || dark(p + u) || dark(p - u) || dark(p + u * 2) || dark(p - u * 2)) {
              hits++;
            }
            if (dark(p + u * 4) && dark(p - u * 4)) wide++;
          }
          return hits >= 13 && wide < 5;
        }

        // Search for the shared extension-line projection shift along u.
        // In ISO drawings extension lines are either perpendicular (shift=0)
        // or at +-30 deg (shift ~= +-depth * tan(30 deg)). Test a clean grid.
        final maxShift = (depth * .82).round();
        double? bestShift;
        List<double> bestWitnesses = const [];
        for (int s = -maxShift; s <= maxShift; s += 2) {
          final v = across * depth + u * s.toDouble();
          final found = <double>[];
          int? runStart;
          var runEnd = -1;
          final tStart = scanMin.floor();
          final tEnd = scanMax.ceil();
          for (int t = tStart; t <= tEnd; t += 2) {
            if (hasExtension(t.toDouble(), v)) {
              runStart ??= t;
              runEnd = t;
            } else if (runStart != null) {
              if (runEnd - runStart <= 10) {
                found.add((runStart + runEnd) / 2);
              }
              runStart = null;
            }
          }
          if (runStart != null && runEnd - runStart <= 10) {
            found.add((runStart + runEnd) / 2);
          }
          if (found.length > bestWitnesses.length) {
            bestWitnesses = found;
            bestShift = s.toDouble();
          }
        }
        if (bestShift == null || bestWitnesses.length < 3) continue;

        // Refine witness positions at 1-px resolution using the winning shift.
        final v = across * depth + u * bestShift;
        final witnesses = <double>[];
        int? runStart;
        var runEnd = -1;
        for (int t = scanMin.floor(); t <= scanMax.ceil(); t++) {
          if (hasExtension(t.toDouble(), v)) {
            runStart ??= t;
            runEnd = t;
          } else if (runStart != null) {
            if (runEnd - runStart <= 10) {
              witnesses.add((runStart + runEnd) / 2);
            }
            runStart = null;
          }
        }
        if (runStart != null && runEnd - runStart <= 10) {
          witnesses.add((runStart + runEnd) / 2);
        }
        if (witnesses.length < 3) continue;

        // Evaluate every consecutive pair of extension lines along the chain.
        for (int k = 0; k + 1 < witnesses.length; k++) {
          if (breaks.length >= 40) return;
          final t0 = witnesses[k], t1 = witnesses[k + 1];
          final spanLen = t1 - t0;
          // Short spans (< 75 px) are valve bodies (e.g. 146) or fitting gaps.
          if (spanLen < 75) continue;
          final a = origin + u * t0;
          final b = origin + u * t1;
          if (a.dx < 4 || a.dx >= w - 4 || a.dy < 4 || a.dy >= h - 4 ||
              b.dx < 4 || b.dx >= w - 4 || b.dy < 4 || b.dy >= h - 4) {
            continue;
          }

          // Skip if already detected.
          bool duplicate(IsoDotLine old) {
            final p = px(old.a), q = px(old.b);
            return ((a - p).distance < 10 && (b - q).distance < 10) ||
                ((a - q).distance < 10 && (b - p).distance < 10);
          }
          if (breaks.keys.any(duplicate)) continue;

          // Require an inline printed number breaking the dimension shaft.
          final crossings = <Offset>[];
          final label = _compactPrint(a, b, dark, shortTail: true, chainSpan: true, crossings: crossings);
          if (label == null ||
              _jointBetween(dots, a, b, label.halfWidth, label.shift)) {
            continue;
          }

          // Require a continuous solid thick pipe underneath this span.
          // Valve body spans (bow-tie symbols) fail this check.
          final pipeA = a + v;
          final pipeB = b + v;
          final inset = math.min(14.0, spanLen * .14);
          var pipeSamples = 0;
          var pipeThick = 0;
          var bestDy = 0;
          // Find the local pipe centerline offset within +-3 px (tolerates slight tilt).
          var bestDyHits = -1;
          for (int dy = -3; dy <= 3; dy++) {
            var hits = 0;
            for (int m = 0; m < 16; m++) {
              final s = inset + (spanLen - 2 * inset) * (m / 15);
              final p = pipeA + u * s + across * dy.toDouble();
              if (dark(p) && dark(p + across) && dark(p - across)) hits++;
            }
            if (hits > bestDyHits) {
              bestDyHits = hits;
              bestDy = dy;
            }
          }
          final adjA = pipeA + across * bestDy.toDouble();
          final adjB = pipeB + across * bestDy.toDouble();
          for (int m = 0; m < 32; m++) {
            final s = inset + (spanLen - 2 * inset) * (m / 31);
            final p = adjA + u * s;
            pipeSamples++;
            if (dark(p) && (dark(p + across) || dark(p - across))) {
              pipeThick++;
            }
          }
          if (pipeThick < pipeSamples * .90) continue;

          final key = (a: unit(a), b: unit(b));
          breaks[key] = label;
          compact.add(key);
          chainPipes[key] = (a: unit(adjA), b: unit(adjB));
        }
      }
    }
  }
}
bool _overlapsChainLine(IsoDotLine old, IsoDotLine span, IsoDotLine pipe, int w, int h) {
  Offset px(Offset p) => Offset(p.dx * w, p.dy * h);
  bool nearAxis(IsoDotLine ref) {
    final a = px(ref.a), b = px(ref.b);
    final d = b - a;
    final len = d.distance;
    if (len < 10) return false;
    final u = d / len, n = Offset(-u.dy, u.dx);
    final p = px(old.a), q = px(old.b);
    final od = q - p;
    final olen = od.distance;
    if (olen < 10) return false;
    final ou = od / olen;
    if ((u.dx * ou.dx + u.dy * ou.dy).abs() < .98) return false;
    final dp = ((p - a).dx * n.dx + (p - a).dy * n.dy).abs();
    final dq = ((q - a).dx * n.dx + (q - a).dy * n.dy).abs();
    if (dp > 14 || dq > 14) return false;
    final tp = (p - a).dx * u.dx + (p - a).dy * u.dy;
    final tq = (q - a).dx * u.dx + (q - a).dy * u.dy;
    final lo = math.min(tp, tq), hi = math.max(tp, tq);
    return hi > -8 && lo < len + 8;
  }
  return nearAxis(span) || nearAxis(pipe);
}
