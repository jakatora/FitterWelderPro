part of 'iso_dimension_dots.dart';

// An offset is a dashed path of two or three legs closed by the solid
// centreline. Work in pixels for angles. No pixel length becomes a cut.
List<IsoOffsetPath> _offsetLines(
    List<IsoDotLine> lines, int w, int h, bool Function(Offset) dark) {
  if (lines.length < 2 || lines.length > 80) return const [];
  Offset pixels(Offset p) => Offset(p.dx * w, p.dy * h);
  final legs = <IsoDotLine, IsoDotLine>{};
  final limit = math.min(380, math.min(w, h) ~/ 2);
  for (final span in lines) {
    final a = pixels(span.a), b = pixels(span.b);
    final d = b - a;
    if (d.distance < 72) continue;
    final u = d / d.distance;
    final normal = Offset(-u.dy, u.dx);
    final candidates = <Offset>[];
    void trace(double slope) {
      for (final sign in [-1.0, 1.0]) {
        final n = normal * sign;
        var misses = 0;
        bool thin(Offset p) =>
            dark(p) ||
            dark(p + u) ||
            dark(p - u) ||
            dark(p + u * 2) ||
            dark(p - u * 2);
        for (var k = 6; k <= limit; k++) {
          final move = (n + u * slope) * k.toDouble();
          if (!thin(a + move) || !thin(b + move)) {
            if (++misses > 4) break;
            continue;
          }
          if (k < 16) continue;
          final start = a + move;
          var ink = 0, gaps = 0, blank = 0, longest = 0;
          for (var j = 0; j < 80; j++) {
            final p = start + d * (.05 + .9 * j / 79);
            if (dark(p) || dark(p + n) || dark(p - n)) {
              if (blank >= 2) gaps++;
              blank = 0;
              ink++;
            } else if (++blank > longest) {
              longest = blank;
            }
            if (longest > 9) break;
          }
          if (longest <= 9 && ink >= 34 && ink <= 66 && gaps >= 4) {
            candidates.add(move);
          }
        }
      }
    }

    trace(0);
    // In a tilted photograph the witness lines can drift along the
    // dimension. Require the same small drift on both continuous arms.
    // Retain the dashed-stroke check at the far end of each trial.
    if (candidates.isEmpty) {
      for (var i = 1; i <= 7; i++) {
        trace(i / 32);
        trace(-i / 32);
      }
    }
    if (candidates.isEmpty ||
        candidates.any((v) => (v - candidates.first).distance > 6)) {
      continue;
    }
    final delta =
        candidates.reduce((x, y) => x + y) / candidates.length.toDouble();
    legs[span] = (a: a + delta, b: b + delta);
  }
  if (legs.length < 2 || legs.length > 30) return const [];
  bool independent(IsoDotLine a, IsoDotLine b) {
    final x = a.b - a.a, y = b.b - b.a;
    final cosine =
        (x.dx * y.dx + x.dy * y.dy).abs() / (x.distance * y.distance);
    return (cosine - .5).abs() < .12;
  }

  Offset? farEnd(IsoDotLine leg, Offset join) {
    if ((leg.a - join).distance <= 6) return leg.b;
    if ((leg.b - join).distance <= 6) return leg.a;
    return null;
  }

  bool pipe(Offset a, Offset b) {
    final d = b - a;
    if (d.distance < 72) return false;
    final n = Offset(-d.dy, d.dx) / d.distance;
    var ink = 0;
    for (int i = 0; i <= 40; i++) {
      final p = a + d * (i / 40);
      if (dark(p) && dark(p + n * 2) && dark(p - n * 2)) ink++;
    }
    // Dot centres and rasterized butt caps can differ by a pixel after
    // rotation. Probe just inside the stroke, never beyond its ends.
    final inset = d * (2 / d.distance);
    return ink >= 39 && dark(a + inset) && dark(b - inset);
  }

  Offset unit(Offset p) => Offset(p.dx / w, p.dy / h);
  final paths = <IsoOffsetPath>[];
  // A planar offset closes a triangle. Visit each unordered pair once,
  // whichever way round the dot detector returned the two spans.
  final entries = legs.entries.toList();
  for (int i = 0; i < entries.length; i++) {
    final first = entries[i];
    for (final next in entries.skip(i + 1)) {
      if (!independent(first.value, next.value)) continue;
      for (final join in [first.value.a, first.value.b]) {
        final a = farEnd(first.value, join)!;
        final b = farEnd(next.value, join);
        if (b == null || !pipe(a, b)) continue;
        paths
            .add((legs: {first.key, next.key}, pipe: (a: unit(a), b: unit(b))));
      }
    }
  }
  for (final middle in entries) {
    for (final start in legs.entries) {
      final a = farEnd(start.value, middle.value.a);
      if (a == null || !independent(start.value, middle.value)) continue;
      for (final end in legs.entries) {
        final b = farEnd(end.value, middle.value.b);
        if (b == null ||
            !independent(end.value, middle.value) ||
            !independent(start.value, end.value) ||
            !pipe(a, b)) {
          continue;
        }
        paths.add((
          legs: {start.key, middle.key, end.key},
          pipe: (a: unit(a), b: unit(b))
        ));
      }
    }
  }
  return paths;
}
