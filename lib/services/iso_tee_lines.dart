part of 'iso_dimension_dots.dart';

/// Only a header resolved on BOTH sides of its centre can act as a
/// witness. Follow a thin far witness back to the header and require a
/// parallel, continuous heavy branch. Never infer millimetres from pixels.
void _findTeeLines(
    List<IsoDotLine> lines,
    Map<IsoDotLine, IsoDotLine> pipes,
    int w,
    int h,
    bool Function(Offset) dark,
    List<Offset> dots,
    List<IsoDotLine>? outletStarts) {
  if (pipes.length < 2 || lines.length > 120) return;
  Offset px(Offset p) => Offset(p.dx * w, p.dy * h);
  Offset unit(Offset p) => Offset(p.dx / w, p.dy / h);
  double dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;
  final added = <IsoDotLine, IsoDotLine>{};
  final headers = pipes.keys.toList();
  // Without a shared witness there can be no header to check.
  final points = <Offset>{};
  if (!headers.any((line) => !points.add(line.a) || !points.add(line.b))) {
    return;
  }
  final probes = <(Offset, Offset), Offset?>{};
  Offset? probe(Offset joint, Offset axis) => probes.putIfAbsent(
        (joint, axis),
        () => _outletRay(joint, axis, dark),
      );
  final witnesses = <(IsoDotLine, Offset?)>[
    for (final l in lines)
      if (!pipes.containsKey(l)) (l, null),
  ];
  // At a second tee the junction dot merges into a heavy stroke. The
  // next verified length still has a witness to that exact junction.
  // Require a separate outlet there, not a random crossing of thin ink.
  for (final e in pipes.entries) {
    final pipe = e.value;
    for (final (joint, tip, mark) in [
      (pipe.a, pipe.b, e.key.a),
      (pipe.b, pipe.a, e.key.b),
    ]) {
      final along = px(tip) - px(joint);
      if (pipes.values.any((other) {
            if (other == pipe ||
                ((px(other.a) - px(joint)).distance > 8 &&
                    (px(other.b) - px(joint)).distance > 8)) {
              return false;
            }
            final out = px(other.b) - px(other.a);
            return (along.dx * out.dy - along.dy * out.dx).abs() >
                .15 * along.distance * out.distance;
          }) ||
          probe(px(joint), along) != null) {
        witnesses.add(((a: joint, b: mark), along));
      }
    }
  }
  for (final (i, first) in headers.indexed) {
    for (final second in headers.skip(i + 1)) {
      final l = pipes[first]!, r = pipes[second]!;
      // Require adjacent dimensions with a common printed dot too.
      if (first.a != second.a &&
          first.a != second.b &&
          first.b != second.a &&
          first.b != second.b) {
        continue;
      }
      for (final p in [px(l.a), px(l.b)]) {
        for (final q in [px(r.a), px(r.b)]) {
          if ((p - q).distance > 8) continue;
          final centre = (p + q) * .5;
          final left = px(l.a) + px(l.b) - p - centre,
              right = px(r.a) + px(r.b) - q - centre;
          if (left.distance < 50 ||
              right.distance < 50 ||
              dot(left, right) > -.996 * left.distance * right.distance) {
            continue;
          }
          final axis = right / right.distance;
          for (final (witness, continuation) in witnesses) {
            for (final end in [px(witness.a), px(witness.b)]) {
              final shift = px(witness.a) + px(witness.b) - end * 2;
              final branch = end - centre;
              final length = branch.distance;
              if (length < 80 ||
                  shift.distance < 40 ||
                  shift.distance > 400 ||
                  dot(axis, shift).abs() < .994 * shift.distance ||
                  // Isometric axes on paper often meet at 60° or 120°.
                  dot(axis, branch).abs() > .64 * length) {
                continue;
              }
              if (continuation != null &&
                  (end != px(witness.a) ||
                      dot(branch, continuation) <
                          .996 * length * continuation.distance)) {
                continue;
              }
              final ray = branch / length;
              final normal = Offset(-ray.dy, ray.dx);
              final sign = dot(shift, axis).sign;
              final arm = dot(shift, axis);
              if (arm.abs() + 8 > (sign > 0 ? right : left).distance) continue;
              bool ink(Offset point) =>
                  dark(point) || dark(point + normal) || dark(point - normal);
              bool heavy(Offset point) =>
                  dark(point) &&
                  dark(point + normal * 2) &&
                  dark(point - normal * 2);
              int solid = 0;
              for (int k = 1; k < 40; k++) {
                final v = centre + branch * (k / 40);
                if (heavy(v) || heavy(v + normal) || heavy(v - normal)) solid++;
              }
              if (solid < 38) continue;
              final tip = end + shift;
              final choices = <Offset>[];
              for (var n = -6; n <= 6; n++) {
                final start = centre + axis * (arm + n);
                if (!dark(start)) continue;
                int hits = 0, broad = 0;
                for (int k = 1; k < 50; k++) {
                  final v = Offset.lerp(start, tip, k / 50)!;
                  if (ink(v)) hits++;
                  if (heavy(v)) broad++;
                }
                if (hits >= 48 && broad <= 4) choices.add(start);
              }
              if (choices.isEmpty || choices.length > 7) continue;
              final start = choices[choices.length ~/ 2];
              final delta = tip - start;
              // Never merge successive dimensions into one long span.
              if (dots.any((point) {
                final t = dot(point - start, delta) / delta.distanceSquared;
                return t > .02 &&
                    t < .98 &&
                    (start + delta * t - point).distance < 4;
              })) {
                continue;
              }
              final a = unit(start), b = unit(tip);
              bool same(IsoDotLine other) =>
                  ((a - other.a).distance < .015 &&
                      (b - other.b).distance < .015) ||
                  ((a - other.b).distance < .015 &&
                      (b - other.a).distance < .015);
              if (lines.any(same) || added.keys.any(same)) continue;
              added[(a: a, b: b)] = (a: unit(centre), b: unit(end));
              if (added.length > 24) return;
            }
          }
        }
      }
    }
  }
  lines.addAll(added.keys);
  pipes.addAll(added);
  if (outletStarts == null || pipes.length > 32) return;

  // A pair of independently measured through arms may have a third stroke
  // with no witnesses. Keep only the origin and a short direction cue.
  // This is NOT a span, and must never enter the printed label index.
  final ends = <Offset, List<({Offset centre, Offset far})>>{};
  for (final e in pipes.entries) {
    final pipe = e.value;
    (ends[e.key.a] ??= []).add((centre: px(pipe.a), far: px(pipe.b)));
    (ends[e.key.b] ??= []).add((centre: px(pipe.b), far: px(pipe.a)));
  }
  for (final pair in ends.values) {
    if (pair.length != 2) continue;
    final a = pair.first, b = pair.last;
    if ((a.centre - b.centre).distance > 8) continue;
    final mid = (a.centre + b.centre) / 2;
    final u = a.far - mid, v = b.far - mid;
    if (u.distance < 50 ||
        v.distance < 50 ||
        dot(u, v) > -.996 * u.distance * v.distance) {
      continue;
    }
    if (pipes.values
            .where((p) =>
                (px(p.a) - mid).distance < 10 || (px(p.b) - mid).distance < 10)
            .length !=
        2) {
      continue;
    }
    final ray = probe(mid, u);
    if (ray != null) outletStarts.add((a: unit(mid), b: unit(mid + ray)));
  }
}

/// Follow a single thick, bounded stroke near a junction. Reject a crossing,
/// broad shading, short symbols and thin dimension lines. The far end of
/// this 72-pixel sample is not a fitting or a measured pipe end.
Offset? _outletRay(Offset origin, Offset axis, bool Function(Offset) dark) {
  final hits = <Offset>[];
  if (axis.distance < 46) return null;
  final along = axis / axis.distance;
  for (int i = 0; i < 180; i++) {
    final angle = i * math.pi / 90;
    final d = Offset(math.cos(angle), math.sin(angle));
    if ((along.dx * d.dy - along.dy * d.dx).abs() < .48) continue;
    final normal = Offset(-d.dy, d.dx);
    bool solid(double r) {
      final p = origin + d * r;
      return dark(p) && dark(p + normal * 2) && dark(p - normal * 2);
    }

    if (!solid(36) || !solid(72)) continue;
    var ink = 0, border = 0;
    for (int j = 0; j < 16; j++) {
      final r = 24.0 + j * 3;
      final p = origin + d * r;
      if (solid(r)) ink++;
      if (!dark(p + normal * 13) && !dark(p - normal * 13)) border++;
    }
    if (ink < 15 || border < 12) continue;
    if (hits.isNotEmpty && (hits.first - d).distance > .18) return null;
    hits.add(d);
  }
  if (hits.length < 2) return null;
  final sum = hits.reduce((a, b) => a + b);
  return sum * (72 / sum.distance);
}
