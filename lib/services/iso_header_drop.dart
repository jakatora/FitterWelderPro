part of 'iso_dimension_dots.dart';

// A drop can share a dimension tip with a measured elbow. At the other
// end the arrow is embedded in the heavy header. Require that header on
// BOTH sides, a terminating branch and a separate thin witness leading
// into the junction. Nothing here determines DN, a fitting or a takeout.
void _headerDrops(
    List<IsoDotLine> strokes,
    int w,
    int h,
    bool Function(Offset) dark,
    Map<IsoDotLine, _PrintGap> breaks,
    Set<IsoDotLine> compact,
    Map<IsoDotLine, IsoDotLine> drops) {
  Offset px(Offset p) => Offset(p.dx * w, p.dy * h);
  Offset unit(Offset p) => Offset(p.dx / w, p.dy / h);
  double dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;
  final arms = <IsoDotLine>[];
  for (final l in strokes) {
    final len = (l.a - l.b).distance;
    if (len >= 105 && len < 820) arms.addAll([l, (a: l.b, b: l.a)]);
  }
  var attempts = 0;
  for (final previous in compact.toList()) {
    final leg = _followExtensions(previous, w, h, dark,
        allowStubs: true, shift: breaks[previous]?.shift);
    if (leg == null) continue;
    for (final (tip, corner) in [
      (px(previous.a), px(leg.a)),
      (px(previous.b), px(leg.b))
    ]) {
      final v = corner - tip;
      if (v.distance < 35 || v.distance > 145) continue;
      final prior = px(previous.b) - px(previous.a);
      for (final first in arms) {
        if ((first.a - tip).distance > 6) continue;
        final d = first.b - first.a, u = d / d.distance;
        final n = Offset(-u.dy, u.dx);
        if ((dot(prior, u).abs() / prior.distance - .5).abs() > .085 ||
            (dot(v, u) / v.distance + .5).abs() > .095) {
          continue;
        }
        final a = first.a + u;
        if (!_compactHead(a, u, dark) && !_shortSolidHead(a, u, dark)) continue;
        for (final last in arms) {
          final dl = last.b - last.a;
          final length = dot(last.a - a, u);
          final gap = dot(last.b - first.b, u);
          if (length < 270 ||
              length < v.distance * 4 ||
              gap < 9 ||
              gap > 84 ||
              (d.distance - dl.distance).abs() > 51 ||
              dot(last.a - a, n).abs() > 2 ||
              dot(last.b - a, n).abs() > 2 ||
              dot(dl, u) >= 0) {
            continue;
          }
          if (++attempts > 36 || breaks.length >= 40) return;
          if (breaks.keys.any((l) =>
              _sameCompactStroke(l, (a: unit(a), b: unit(last.a)), w, h, 9))) {
            continue;
          }
          final crossings = <Offset>[];
          final b = a + u * (length - 3);
          final label = _compactPrint(a, b, dark, crossings: crossings);
          if (label == null ||
              crossings.length < 2 ||
              gap > label.halfWidth * 2 + 5) {
            continue;
          }
          final mark = (crossings.first + crossings.last) / 2;
          // Centre the straight run independently of the rounded bend.
          final mid = corner + u * (length * .5);
          final stripe = [
            for (int j = -9; j <= 9; j++)
              if ([-28.0, 0.0, 28.0]
                  .every((x) => dark(mid + u * x + n * j.toDouble())))
                j
          ];
          if (stripe.length < 5 ||
              stripe.length > 12 ||
              stripe.last - stripe.first + 1 != stripe.length) {
            continue;
          }
          final start = corner + n * ((stripe.last + stripe.first) / 2);
          final base = start + u * dot(b - a, u);
          final across = dot(start - a, n);
          final projection = n * across - u * (across.abs() / math.sqrt(3));
          final joint = _findHeaderJoint(base, mark, u, projection, dark);
          if (joint == null) continue;
          final end = a + u * dot(joint - corner, u);
          if ((b - end).distance > 4 || !dark(end)) continue;
          var broad = 0, count = 0;
          for (int k = 18; k < (joint - corner).distance - 4; k++) {
            final p = start + u * k.toDouble();
            if (!dark(p) || !dark(p + n) || !dark(p - n)) break;
            if (dark(p + n * 2) && dark(p - n * 2)) broad++;
            count++;
          }
          if (count < (joint - corner).distance - 23 || broad < count * .9) {
            continue;
          }
          final span = (a: unit(a), b: unit(end));
          breaks[span] = (
            halfWidth: label.halfWidth,
            shift: label.shift + dot(b - end, u) / 2,
            blank: false
          );
          compact.add(span);
          drops[span] = (a: unit(start), b: unit(joint));
        }
      }
    }
  }
}

Offset? _findHeaderJoint(
    Offset base, Offset mark, Offset u, Offset v, bool Function(Offset) dark) {
  final t = v / v.distance;
  final n = Offset(-t.dy, t.dx), normal = Offset(-u.dy, u.dx);
  bool thick(Offset p, Offset axis) =>
      dark(p) && dark(p + axis) && dark(p - axis);
  // Locate the centre of the transverse stroke, not its outside edge.
  final offsets = <int>[];
  for (int j = -7; j <= 7; j++) {
    final center = base + u * j.toDouble();
    if ([-30.0, -17.0, 17.0, 30.0].every((x) => thick(center + t * x, n))) {
      offsets.add(j);
    }
  }
  if (offsets.isEmpty ||
      offsets.first == -7 ||
      offsets.last == 7 ||
      offsets.last - offsets.first + 1 != offsets.length) {
    return null;
  }
  final joint = base + u * ((offsets.first + offsets.last) / 2);
  if (((joint - mark).distance - v.distance).abs() > 7) return null;
  var wide = 0;
  for (int x = -v.distance.ceil() - 16; x <= 38; x++) {
    final p = joint + t * x.toDouble();
    if (!thick(p, n)) return null;
    if (thick(p, n * 2)) wide++;
  }
  if (wide < .74 * (v.distance + 54)) return null;
  for (int i = 14; i < 40; i++) {
    if (thick(joint + u * i.toDouble(), normal)) return null;
  }
  var thin = 0;
  for (int j = 4; j <= 14; j++) {
    final p = Offset.lerp(mark, joint, j / 20)!;
    if (thick(p, normal * 4)) return null;
    if (dark(p) || dark(p + u) || dark(p - u)) thin++;
  }
  return thin >= 10 ? joint : null;
}
