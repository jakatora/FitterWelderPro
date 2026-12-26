part of 'iso_dimension_dots.dart';

// A witness may meet two small solid heads tip to tip. Measure widening
// inside the shaft, clear of the shared tip and the adjacent dimension.
bool _compactHead(Offset p, Offset u, bool Function(Offset) dark) {
  final n = Offset(-u.dy, u.dx);
  int width(int x) {
    final q = p + u * x.toDouble();
    var count = 0;
    for (var y = -5; y <= 5; y++) {
      if (dark(q + n * y.toDouble())) count++;
    }
    return count;
  }

  var shaft = 0;
  for (int i = 23; i <= 30; i++) {
    final size = width(i);
    if (size == 0 || size > 4) return false;
    shaft += size;
  }
  var wide = 0, peak = 0;
  for (int i = 8; i <= 20; i++) {
    final size = width(i);
    peak = math.max(size, peak);
    if (size > 9) return false;
    if (size >= 4 && size * 8 >= shaft + 13) wide++;
  }
  return wide >= 3 &&
      math.min(width(6), width(7)) < peak &&
      width(7) * 8 <= shaft + 23;
}

// A small solid arrow can meet another one at a shared witness.
// Look for a widening on *both* sides, then an abrupt drop to a
// continuous narrow shaft. Only for paired arms with full extensions.
bool _shortSolidHead(Offset p, Offset u, bool Function(Offset) dark) {
  final n = Offset(-u.dy, u.dx);
  int width(int x) {
    final q = p + u * x.toDouble();
    if (!dark(q)) return 0;
    var ink = 1;
    for (final step in [n, -n]) {
      for (int j = 1; j <= 5 && dark(q + step * j.toDouble()); j++) {
        ink++;
      }
    }
    return ink;
  }

  final shaft = width(21);
  if (shaft < 1 || shaft > 3) return false;
  for (int i = 16; i <= 28; i++) {
    if (width(i) != shaft) return false;
  }
  for (var base = 8; base <= 14; base++) {
    final w = width(base);
    if (w < shaft + 3 || w > 8 || width(base - 1) < w - 1 ||
        width(base + 1) > w || width(base + 2) > shaft + 1 ||
        width(base + 3) != shaft || width(base + 4) != shaft) {
      continue;
    }
    final inner = math.min(width(base - 4), width(base - 3));
    if (inner < shaft + 1 || inner >= w) continue;
    final q = p + u * base.toDouble();
    if (dark(q + n) && dark(q - n)) return true;
  }
  return false;
}

// Some CAD exports leave almost no white margin between the first digit
// and the line. Locate the whole block of ink off the thin axis instead of
// trusting where a line walker stops (it can walk into a 4 or a 7).
_PrintGap? _compactPrint(Offset a, Offset b, bool Function(Offset) dark,
    {List<Offset>? crossings, bool shortTail = false, bool chainSpan = false}) {
  final mid = (a + b) / 2;
  final length = (b - a).distance;
  final u = (b - a) / length, n = Offset(-u.dy, u.dx);
  final radius = math.min(80, (length * (chainSpan ? .38 : shortTail ? .27 : .2)).floor());
  var first = radius, last = -radius;
  for (int x = -radius; x <= radius; x++) {
    final p = mid + u * x.toDouble();
    for (int y = 3; y <= 16; y++) {
      if (dark(p + n * y.toDouble()) || dark(p - n * y.toDouble())) {
        first = math.min(first, x);
        last = x;
        break;
      }
    }
  }
  final shift = (first + last) / 2;
  final half = (last - first) / 2 + 4;
  if (shift.abs() > (chainSpan ? 8 : 3) || half < 15 || half + (chainSpan ? 2 : 4) >= radius) return null;
  // A boxed item number on the parallel pipe can overlap the digit
  // columns. Separate it only across four clean rows outside the
  // compact print band. Never crop through the digits themselves.
  final center = mid + u * shift;
  var groups = _printGlyphs(center, u, half, dark);
  if (groups.any((g) => g.top < -20 || g.bottom > 21)) {
    for (int x = -half.floor() + 2; x < half - 1; x++) {
      final column = center + u * x.toDouble();
      for (int y = 17; y <= 20; y++) {
        final d = n * y.toDouble();
        if (dark(column + d) || dark(column - d)) return null;
      }
    }
    groups = _printGlyphs(center, u, half, dark, reach: 16);
    if (_possiblyClippedNumber(groups)) return null;
  }
  // The very end of a thick shaft can form a tiny separate box
  // inside the four-pixel margin. Ignore it for the glyph-height
  // check only if it continues out of the crop as the same stroke.
  // Never remove ink from the image used for OCR.
  if (groups.length >= 2) {
    bool shaftEnd(Rect box, double sign) {
      final edge = sign < 0 ? -box.right : box.left;
      if (edge < half - 3 || box.width > 3 || box.height > 4 ||
          box.top < -2 || box.bottom > 3) {
        return false;
      }
      for (int i = 0; i <= 8; i++) {
        final p = center + u * ((edge + i) * sign);
        if (!dark(p) || dark(p + n * 4) || dark(p - n * 4)) return false;
      }
      return true;
    }

    if (shaftEnd(groups.first, -1)) groups.removeAt(0);
    if (shaftEnd(groups.last, 1)) groups.removeLast();
  }
  if (groups.isEmpty || groups.length > 6) return null;
  final text = groups.reduce((a, b) => a.expandToInclude(b));
  if (text.height < 10 ||
      text.height > 32 ||
      text.width < 1.35 * text.height ||
      text.center.dy.abs() > text.height * .2 ||
      groups.any(
          (g) => g.height < text.height * .72 || g.top >= 0 || g.bottom <= 0)) {
    return null;
  }
  // A continuous dimension with a neighbouring symbol is not inline.
  var white = 0;
  for (int x = first; x <= last; x++) {
    final p = mid + u * x.toDouble();
    if (!dark(p) && !dark(p + n) && !dark(p - n)) white++;
  }
  if (white < 2) return null;
  for (final side in [-1.0, 1.0]) {
    final headMargin = chainSpan ? 24.0 : 25.0; for (var k = half + 7; k < length / 2 - headMargin; k++) {
      final p = mid + u * (k * side);
      if (!dark(p) && !dark(p + n) && !dark(p - n)) return null;
      if (dark(p + n * 3) && dark(p - n * 3)) {
        if (crossings == null ||
            crossings.length >= 12 ||
            (crossings.isNotEmpty && (crossings.first - p).distance > 12)) {
          return null;
        }
        crossings.add(p);
      }
    }
  }
  return (halfWidth: half, shift: shift, blank: false);
}

// A rounded elbow can leave white space between the end of the witness
// and the theoretical centre. Match equal stubs or one stub and a turn
// and one heavy run. Do not bridge a broken witness or an unseen pipe.
Offset? _stubProjection(Offset a, Offset b, Offset across, double depth,
    bool Function(Offset) dark) {
  final length = (b - a).distance;
  if (depth < 32 || depth > 140 || length < depth * 4) return null;
  final u = (b - a) / length;
  double? reach(Offset tip, Offset v) {
    var end = 0, missing = 0;
    for (int i = 10; i <= depth * .85; i++) {
      final p = tip + v * (i / depth);
      final hit = dark(p) ||
          dark(p + u) ||
          dark(p - u) ||
          dark(p + u * 2) ||
          dark(p - u * 2);
      if (!hit) {
        missing++;
      } else {
        if (missing > 1 || (dark(p + u * 4) && dark(p - u * 4))) return null;
        end = i;
        missing = 0;
      }
    }
    return end >= depth * .54 && end <= depth * .80 ? end.toDouble() : null;
  }

  // One arrow can end on the outgoing leg of an elbow. The opposite
  // thin extension must establish the projection. Require a solid leg
  // on both sides of that arrow, ending at the measured run. A crossing
  // that continues beyond either pipe axis isn't an elbow.
  bool returnsAt(Offset tip, Offset v, Offset outward) {
    final t = v / v.distance;
    final n = Offset(-t.dy, t.dx);
    final corner = tip + v;
    bool thick(Offset p, Offset normal) =>
        dark(p) && dark(p + normal) && dark(p - normal);
    var broad = 0, count = 0;
    for (int k = -28; k <= v.distance - 17; k++) {
      final p = tip + t * k.toDouble();
      if (!thick(p, n)) return false;
      if (dark(p + n * 2) && dark(p - n * 2)) broad++;
      count++;
    }
    if (broad < count * .57) return false;
    for (final dir in [outward, t]) {
      final side = Offset(-dir.dy, dir.dx);
      int hits = 0;
      for (var i = 10; i <= 27; i++) {
        final p = corner + dir * i.toDouble();
        var width = 0;
        for (int j = -6; j <= 6; j++) {
          width = dark(p + side * j.toDouble()) ? width + 1 : 0;
          if (width >= 5) break;
        }
        if (width >= 5 && ++hits >= 5) return false;
      }
    }
    return _connectedIsoBend(corner, t, outward, dark);
  }

  final choices = <Offset>[];
  final limit = (depth * .8).floor();
  for (int j = -limit; j <= limit; j++) {
    final v = across * depth + u * j.toDouble();
    final first = reach(a + u * 2, v);
    final last = reach(b - u * 2, v);
    if (first != null && last != null) {
      if ((last - first).abs() <= 3) choices.add(v);
    } else if (first != null && returnsAt(b - u * 2, v, u) ||
        last != null && returnsAt(a + u * 2, v, -u)) {
      choices.add(v);
    }
  }
  if (choices.isEmpty || (choices.last - choices.first).distance > 12.1) {
    return null;
  }
  final delta = choices[choices.length ~/ 2];
  final inset = math.min(depth * .45, length * .045);
  int wide = 0, samples = 0;
  for (var x = inset; x <= length - inset; x += 2) {
    final p = a + delta + u * x;
    if (!dark(p) || !dark(p + across) || !dark(p - across)) return null;
    samples++;
    if (dark(p + across * 2) && dark(p - across * 2)) wide++;
  }
  if (wide < samples * .94) return null;
  for (final p in [a + delta + u * 3, b + delta - u * 3]) {
    var hit = false;
    for (int i = -12; i <= 12; i++) {
      if (dark(p + across * i.toDouble())) hit = true;
    }
    if (!hit) return null;
  }
  return delta;
}

// A head landing on the returning pipe may be obscured at its tip.
// Demand a separate band of wide ink well inside the thin shaft.
bool _contactHead(Offset p, Offset u, bool Function(Offset) dark) {
  final n = Offset(-u.dy, u.dx);
  int wide = 0;
  for (int i = 8; i <= 30; i++) {
    final q = p + u * i.toDouble();
    var width = 0;
    for (int j = -5; j <= 5; j++) {
      if (dark(q + n * j.toDouble())) width++;
    }
    if (i <= 17 && width >= 5 && width <= 9) wide++;
    if (i >= 18 && (width == 0 || width > 4)) return false;
  }
  return wide >= 3;
}

void _joinCompactArms(
    List<IsoDotLine> arms,
    List<IsoDotLine> whole,
    List<IsoDotLine> contacts,
    List<Offset> dots,
    int w,
    int h,
    bool Function(Offset) dark,
    Map<IsoDotLine, _PrintGap> breaks,
    Set<IsoDotLine> compact) {
  Offset unit(Offset p) => Offset(p.dx / w, p.dy / h);
  void candidate(Offset a, Offset b, double gap) {
    final key = (a: unit(a), b: unit(b));
    bool near(IsoDotLine old) {
      Offset px(Offset p) => Offset(p.dx * w, p.dy * h);
      final p = px(old.a), q = px(old.b);
      return (a - p).distance < 4 && (b - q).distance < 4 ||
          (a - q).distance < 4 && (b - p).distance < 4;
    }

    if (breaks.keys.any(near)) return;
    final label = _compactPrint(a, b, dark);
    if (label == null ||
        gap > label.halfWidth * 2 + 6 ||
        _jointBetween(dots, a, b, label.halfWidth, label.shift)) {
      return;
    }
    breaks[key] = label;
    compact.add(key);
  }

  for (final line in whole) {
    if (breaks.length >= 40) return;
    candidate(line.a, line.b, 0);
  }
  bool onLeg(Offset a, Offset b) {
    final u = (b - a) / (b - a).distance;
    final line = (a: unit(a), b: unit(b));
    final pipe = _followExtensions(line, w, h, dark, allowStubs: true);
    if (pipe == null) return false;
    final end = Offset(pipe.b.dx * w, pipe.b.dy * h);
    final dir = (b - end) / (b - end).distance;
    final n = Offset(-dir.dy, dir.dx);
    bool solid(double k) {
      final p = b - u * 2 + dir * k;
      return dark(p) && dark(p + n) && dark(p - n);
    }

    return solid(15) && solid(25) && solid(-15);
  }

  for (final contact in contacts) {
    final d = contact.a - contact.b;
    if (d.distance < 270) continue;
    final u = d / d.distance;
    if ((_arrowHead(contact.b, u, dark) || _compactHead(contact.b, u, dark)) &&
        _compactPrint(contact.b, contact.a, dark) != null &&
        onLeg(contact.b, contact.a)) {
      candidate(contact.b, contact.a, 0);
    }
  }
  final ordinary = arms.length;
  arms.addAll(contacts);
  for (int i = 0; i < ordinary; i++) {
    final left = arms[i], a = left.a;
    final dl = left.b - a;
    if (dl.distance < 125) continue;
    for (int j = i + 1; j < arms.length; j++) {
      if (breaks.length >= 40) return;
      final right = arms[j], b = right.a;
      final dr = right.b - b, d = b - a;
      final gap = d.distance - dl.distance - dr.distance;
      if (dr.distance < 125 ||
          gap < 12 ||
          gap > 140 ||
          (dl.distance - dr.distance).abs() > 56) {
        continue;
      }
      final u = d / d.distance;
      if ((dl - u * dl.distance).distance > 2.5 ||
          (dr + u * dr.distance).distance > 2.5) {
        continue;
      }
      if (j >= ordinary && !onLeg(a, b)) continue;
      candidate(a, b, gap);
    }
  }
}

// Solid arrow bases and round weld marks can look exactly like two dots.
// Drop a redundant *unsupported* dot pair only on the same ink as the
// measured shaft or its verified pipe. Retain all competing dimensions.
bool _sameCompactStroke(
    IsoDotLine dots, IsoDotLine stroke, int w, int h, double margin) {
  Offset px(Offset p) => Offset(p.dx * w, p.dy * h);
  final a = px(stroke.a), b = px(stroke.b);
  final u = (b - a) / (b - a).distance;
  bool end(Offset p, Offset tip) {
    final v = px(p) - tip;
    // Weld dots at the start of an elbow may sit on the curve
    // itself. Only allow this close to a projected pipe endpoint.
    return (margin > 22 && v.distance <= 10) ||
        (v.distance <= margin && (v.dx * u.dy - v.dy * u.dx).abs() <= 4);
  }

  return end(dots.a, a) && end(dots.b, b) || end(dots.a, b) && end(dots.b, a);
}

// In CAD plots the edge of a diagonal witness can project a few pixels
// beyond the actual tip. Refit pairs of opposed arms, accepting a trim
// only if both heads, the print and both extensions still agree.
void _recoverCompactPair(
    List<IsoDotLine> strokes,
    List<Offset> dots,
    int w,
    int h,
    bool Function(Offset) dark,
    Map<IsoDotLine, _PrintGap> breaks,
    Set<IsoDotLine> compact) {
  Offset unit(Offset p) => Offset(p.dx / w, p.dy / h);
  Offset px(Offset p) => Offset(p.dx * w, p.dy * h);
  final arms = <IsoDotLine>[];
  for (final l in strokes) {
    final length = (l.b - l.a).distance;
    if (length < 90 || length > 850) continue;
    arms.addAll([l, (a: l.b, b: l.a)]);
  }
  var attempts = 0;
  Iterable<Offset> tips(Offset a, Offset dir) sync* {
    for (final k in const [0, 1, 2, 3, -1, -2, 4, 5]) {
      final tip = a + dir * k.toDouble();
      if (_compactHead(tip, dir, dark) ||
          (math.min(dir.dx.abs(), dir.dy.abs()) < .005 &&
              _shortSolidHead(tip, dir, dark))) {
        yield tip;
      }
    }
  }

  for (final (i, left) in arms.indexed) {
    final a = left.a, dl = left.b - a;
    final len = dl.distance;
    final u = dl / len;
    pairs:
    for (final right in arms.skip(i + 1)) {
      final b = right.a, dr = right.b - b, d = b - a;
      final length = d.distance;
      if (length < 230 ||
          (len - dr.distance).abs() > 48 ||
          (d - u * length).distance > 4 ||
          (dr + u * dr.distance).distance > 3) {
        continue;
      }
      final width = length - len - dr.distance;
      if (width < 11 || width > 90) continue;
      if (breaks.keys.any((l) =>
          ((px(l.a) - a).distance < 8 && (px(l.b) - b).distance < 8) ||
          ((px(l.a) - b).distance < 8 && (px(l.b) - a).distance < 8))) {
        continue;
      }
      if (++attempts > 48 || breaks.length >= 40) return;
      final dir = d / length;
      // A thin shaft may fall between two pixel columns. Sample both
      // edges of that same shaft as a pair, never move just one end.
      // Keep every check for ink, both heads, witnesses and solid pipe.
      final normal = Offset(-dir.dy, dir.dx);
      final vertical = d.dx.abs() < .9;
      final horizontal = d.dy.abs() < .9;
      final center = (a + b) / 2;
      Offset snap(Offset p) => vertical
          ? Offset(center.dx.roundToDouble(), p.dy)
          : Offset(p.dx, center.dy.roundToDouble());
      for (final (start, end) in [
        (a, b),
        (a + normal, b + normal),
        (a - normal, b - normal),
        if (vertical || horizontal) (snap(a), snap(b)),
      ]) {
        final axis = (end - start) / (end - start).distance;
        final ends = tips(end, -axis).toList();
        if (ends.isEmpty) continue;
        for (final x in tips(start, axis)) {
          for (final y in ends) {
            final crossings = <Offset>[];
            final label = _compactPrint(x, y, dark, crossings: crossings);
            if (label == null ||
                width > label.halfWidth * 2 + 6 ||
                _jointBetween(dots, x, y, label.halfWidth, label.shift)) {
              continue;
            }
            final line = (a: unit(x), b: unit(y));
            final pipe = _followExtensions(line, w, h, dark,
                allowStubs: true, shift: label.shift);
            if (pipe == null) continue;
            if (crossings.isNotEmpty) {
              final center = (crossings.first + crossings.last) / 2;
              final start = (center - x).distance < (center - y).distance;
              final corner = px(start ? pipe.a : pipe.b);
              final leg = corner - center;
              // Accept only a heavy returning leg passing across the thin
              // shaft close to its own bend. A box or a dot is not a leg.
              if (leg.distance < 28 || leg.distance > 160) continue;
              final step = leg / leg.distance, normal = Offset(-step.dy, step.dx);
              if ((normal.dx * dir.dx + normal.dy * dir.dy).abs() < .55) continue;
              for (int j = -12; j <= leg.distance - 16; j++) {
                final p = center + step * j.toDouble();
                if (!dark(p) || !dark(p + normal) || !dark(p - normal)) {
                  continue pairs;
                }
              }
            }
            breaks[line] = label;
            compact.add(line);
            continue pairs;
          }
        }
      }
    }
  }
}

bool _connectedIsoBend(
    Offset corner, Offset t, Offset outward, bool Function(Offset) dark) {
  // Trace an actual connected bend through the corner, without
  // jumping from one detached stroke to the next.
  const size = 51;
  final origin = Offset(corner.dx.roundToDouble(), corner.dy.roundToDouble()) -
      const Offset(25, 25);
  int index(Offset p) =>
      (p.dy - origin.dy).round() * size + (p.dx - origin.dx).round();
  final pending = [index(corner - t * 20)];
  final finish = index(corner - outward * 20);
  final seen = Uint8List(size * size);
  while (pending.isNotEmpty) {
    final i = pending.removeLast();
    if (seen[i] != 0) continue;
    seen[i] = 1;
    final x = i % size, y = i ~/ size;
    if (x == 0 || y == 0 || x == size - 1 || y == size - 1) continue;
    final p = origin + Offset(x.toDouble(), y.toDouble());
    if (!dark(p) ||
        !(dark(p + const Offset(1, 0)) && dark(p - const Offset(1, 0)) ||
            dark(p + const Offset(0, 1)) && dark(p - const Offset(0, 1)))) {
      continue;
    }
    if (i == finish) return true;
    pending.addAll([i - 1, i + 1, i - size, i + size]);
  }
  return false;
}

// A solid head can hide the actual intersection by several pixels. Only
// refine an existing parallel run when BOTH extension strokes can be
// followed independently. Never infer a length or a new leg from an angle.
void _alignWitnessTips(Map<IsoDotLine, IsoGap> gaps, int w, int h,
    bool Function(Offset) dark, Set<IsoDotLine> compact,
    Set<IsoDotLine> headers) {
  Offset px(Offset p) => Offset(p.dx * w, p.dy * h);
  Offset norm(Offset p) => Offset(p.dx / w, p.dy / h);
  double dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;
  for (final entry in gaps.entries.toList()) {
    final line = entry.key, gap = entry.value;
    if (!compact.contains(line) || headers.contains(line)) continue;
    final a = px(line.a), b = px(line.b);
    final v = px(gap.pipe.a) - a;
    if ((px(gap.pipe.b) - b - v).distance > .5) continue;
    final length = (b - a).distance;
    if (length < 210) continue;
    final u = (b - a) / length;
    final along = dot(u, v);
    final across = v - u * along;
    final depth = across.distance;
    if (depth < 30 || depth > 100 || length < depth * 4) continue;
    // The other isometric axis is a hypothesis, not a snap. Require ink
    // along that axis in a narrow band, even when the head is wide.
    final slope = along.sign / math.sqrt(3);
    final error = (along - depth * slope).abs();
    if (error < 3 || error > depth * .31) continue;
    final direction = across / depth + u * slope;
    double? intersection(Offset tip, {bool thick = false}) {
      final centers = <double>[];
      final count = (depth * .42).round();
      for (int i = 0; i < count; i++) {
        final center = tip + direction * (depth * (thick ? .35 : .20) + i);
        int? first, last;
        var split = false;
        for (int x = -13; x <= 13; x++) {
          if (!dark(center + u * x.toDouble())) continue;
          first ??= x;
          if (last != null && x - last > 2) split = true;
          last = x;
        }
        // A witness can coincide with a heavy outgoing elbow leg.
        if ((thick && split) || first == null || last == null || first == -13 ||
            last == 13 || last - first > (thick ? 14 : 8)) {
          continue;
        }
        centers.add((first + last) / 2);
      }
      if (centers.length < count * .8) return null;
      final median = ([...centers]..sort())[centers.length ~/ 2];
      if (centers.where((x) => (x - median).abs() <= 1).length < count * .75 ||
          (centers.first - centers.last).abs() > 2.5) {
        return null;
      }
      return median;
    }

    final l = intersection(a), r = intersection(b);
    if (l == null && r == null) continue;
    final left = l ?? intersection(a, thick: true);
    final right = r ?? intersection(b, thick: true);
    if (left == null || right == null) continue;
    final start = a + u * left, end = b + u * right;
    final delta = direction * depth;
    if ((delta + u * left - v).distance > 15 ||
        (delta + u * right - v).distance > 15) {
      continue;
    }
    final refined = (a: norm(start), b: norm(end));
    if (line != refined && gaps.containsKey(refined)) continue;
    gaps.remove(line);
    gaps[refined] = (
      pipe: (a: norm(start + delta), b: norm(end + delta)),
      shift: gap.shift - (left + right) / 2,
      halfWidth: gap.halfWidth,
      compact: true,
    );
  }
}
