part of 'iso_dimension_dots.dart';

/// Find two loose ends which could bracket a short return. Inputs and
/// outputs are in upright source pixels. The result is a search region,
/// never a pipe, a fitting or a dimension.
List<IsoDotLine> isoReturnSearchPairs(List<IsoDotLine> pipes) {
  if (pipes.length < 2 || pipes.length > 64) return const [];
  final ends = [
    for (final l in pipes)
      if (l.a.isFinite && l.b.isFinite && (l.a - l.b).distance > 32) ...[
        (a: l.a, b: l.b), (a: l.b, b: l.a),
      ],
  ];
  final free = ends.where((p) =>
      !ends.any((q) => p != q && (p.a - q.a).distance < 18)).toList();
  bool turns(Offset arm, Offset leg) {
    final dot = arm.dx * leg.dx + arm.dy * leg.dy;
    return (dot.abs() / arm.distance / leg.distance - .5).abs() <= .085;
  }

  final matches = <IsoDotLine>[];
  for (final (i, p) in free.indexed) {
    for (final q in free.skip(i + 1)) {
      final d = q.a - p.a;
      if (d.distance < 96 || d.distance > 370 ||
          !turns(p.b - p.a, d) || !turns(q.b - q.a, d)) {
        continue;
      }
      matches.add((a: p.a, b: q.a));
    }
  }
  // An endpoint competing for two different neighbours is ambiguous.
  final used = <Offset, int>{};
  for (final m in matches) {
    used[m.a] = (used[m.a] ?? 0) + 1;
    used[m.b] = (used[m.b] ?? 0) + 1;
  }
  return matches.where((m) => used[m.a] == 1 && used[m.b] == 1).take(2).toList();
}

/// Candidate windows on a large original. A long dark stroke on the
/// overview only tells us where to look. It never supplies a measurement.
List<Rect> isoDetailWindows(
    ({
      Uint8List rgba,
      int width,
      int height,
      int targetWidth,
      int targetHeight
    }) frame) =>
    isoDetailWindowsWithBudget(frame);

/// Same as [isoDetailWindows], with configurable window and pixel budgets
/// (used on deskewed handheld photos where slightly shifted stroke clusters
/// can produce extra candidates).
List<Rect> isoDetailWindowsWithBudget(
    ({
      Uint8List rgba,
      int width,
      int height,
      int targetWidth,
      int targetHeight
    }) frame, {
    int maxWindows = 8,
    int maxPixels = 12000000,
}) {
  final w = frame.width, h = frame.height;
  final tw = frame.targetWidth, th = frame.targetHeight;
  if (w < 64 ||
      h < 64 ||
      w * h > 4194304 ||
      frame.rgba.length != w * h * 4 ||
      tw < w ||
      th < h ||
      tw * th > 28000000) {
    return const [];
  }
  final mask = _inkMask(frame.rgba, w, h);
  bool dark(Offset p) {
    final x = p.dx.round(), y = p.dy.round();
    return x >= 0 && y >= 0 && x < w && y < h && mask[y * w + x] != 0;
  }

  final strokes = <IsoDotLine>[];
  _traceArrows(mask, w, h, dark, [], [], {}, null, strokes, [], [], [], 16);
  final candidates =
      <({Rect rect, double weight, int ink, IsoDotLine line, Offset unit})>[];
  Offset project(Offset p) => Offset(p.dx * tw / w, p.dy * th / h);
  for (final line in strokes) {
    final d = line.b - line.a;
    final length = d.distance;
    if (length < 85) continue;
    final n = Offset(-d.dy, d.dx) / length;
    // The thin page border, title grid and short text strokes shouldn't
    // displace real pipework from the bounded set of detailed inspections.
    var ink = 0;
    for (int k = 0; k < 20; k++) {
      final p = line.a + d * (.1 + .8 * k / 20);
      for (int y = -1; y <= 1; y++) {
        if (dark(p + n * y.toDouble())) ink++;
      }
    }
    if (ink < 33) continue;
    final bounds = Rect.fromPoints(project(line.a), project(line.b));
    // A tall riser or a long diagonal can exceed 2048 px even though
    // both witnesses fit easily within the same pixel budget. Keep the
    // full run and trade some white margin for length on those tiles.
    if (bounds.longestSide > 3000) continue;
    final longRun = bounds.longestSide > 1600;
    final padding = longRun ? 240 : 420;
    final minimum = longRun ? 400 : 720;
    int extent(double side, int page) =>
        (side.ceil() + padding).clamp(math.min(minimum, page), page);
    final width = extent(bounds.width, tw);
    final height = extent(bounds.height, th);
    if (width * height > 4194304) continue;
    final x = (bounds.center.dx - width / 2).round().clamp(0, tw - width);
    final y = (bounds.center.dy - height / 2).round().clamp(0, th - height);
    final rect = Rect.fromLTWH(
        x.toDouble(), y.toDouble(), width.toDouble(), height.toDouble());
    // A dense table may have hundreds of axis-aligned rules. Give
    // sloping pipe runs priority while retaining room for vertical legs.
    final inclined = math.min(d.dx.abs(), d.dy.abs()) > length * .18;
    candidates.add((
      rect: rect,
      weight: length * ink * (inclined ? 2 : 1),
      ink: ink,
      line: line,
      unit: d / length
    ));
  }
  // Prefer turns in a likely pipe route over isolated long table rules.
  // This is a search priority only, never evidence of a fitting or length.
  bool meets(IsoDotLine a, IsoDotLine b) =>
      (a.a - b.a).distance < 12 ||
      (a.a - b.b).distance < 12 ||
      (a.b - b.a).distance < 12 ||
      (a.b - b.b).distance < 12;
  final small = math.max(tw, th) < 5500;
  final ranked = <({Rect rect, double weight, Rect axis})>[];
  for (final item in candidates) {
    // When two close parallel strokes compete, keep the heavier pipe
    // ahead of a thin witness that happens to meet another run.
    final thinWitness = item.ink < 40 &&
        candidates.any((other) =>
            other.ink >= item.ink + 12 &&
            (item.unit - other.unit).distance < .04 &&
            (item.line.a - other.line.a).distance < 32 &&
            (item.line.b - other.line.b).distance < 32);
    final turn = !thinWitness &&
        candidates.any((other) {
          final cross =
              (item.unit.dx * other.unit.dy - item.unit.dy * other.unit.dx)
                  .abs();
          // Leave right-angled grids at their original priority.
          return cross > .28 && cross < .98 && meets(item.line, other.line);
        });
    // On smaller scans the border can outweigh a vertical run because
    // both appear only one or two pixels thick in the overview.
    final rule = small && !turn &&
        math.min(item.unit.dx.abs(), item.unit.dy.abs()) < .04;
    ranked.add((
      rect: item.rect,
      weight: item.weight * (turn ? 4 : rule ? .5 : 1),
      axis: Rect.fromPoints(project(item.line.a), project(item.line.b)),
    ));
  }
  ranked.sort((a, b) => b.weight.compareTo(a.weight));
  final result = <Rect>[];
  var pixels = 0.0;
  // A large crop around an elbow often includes another entire run.
  // Inspect uncovered axes first, especially a riser split between two
  // crops. A smaller redundant view can still help if there is room.
  final deferred = <Rect>[];
  Iterable<Rect> inOrder() sync* {
    for (final item in ranked) {
      final axis = item.axis.inflate(24);
      if (small && result.any((r) =>
          r.contains(axis.topLeft) && r.contains(axis.bottomRight))) {
        deferred.add(item.rect);
      } else {
        yield item.rect;
      }
    }
    yield* deferred;
  }
  for (var r in inOrder()) {
    // Keep a short elbow and the next riser in the same inspection.
    // Preserve the original stroke sampling phase at the top and left.
    if (r.longestSide < 900 && r.width != r.height) {
      final extra = math.min(256, ((1280 - r.longestSide) / 32).floor() * 16);
      final expanded = (r.width > r.height
              ? Rect.fromLTRB(r.left, r.top - extra, r.right, r.bottom + extra)
              : Rect.fromLTRB(r.left - extra, r.top, r.right + extra, r.bottom))
          .intersect(Rect.fromLTWH(0, 0, tw.toDouble(), th.toDouble()));
      if (pixels + expanded.width * expanded.height <= maxPixels) r = expanded;
    }
    if (result.any((old) {
      final common = old.intersect(r);
      return !common.isEmpty &&
          common.width * common.height > r.width * r.height * .72;
    })) {
      continue;
    }
    if (pixels + r.width * r.height > maxPixels) continue;
    pixels += r.width * r.height;
    result.add(r);
    if (result.length == maxWindows) break;
  }
  // Overlapping crops can hide the last part of the next pipe. Keep
  // its two ends together before inspecting the original at full scale.
  for (final l in strokes) {
    final a = project(l.a), b = project(l.b);
    if ((b - a).distance < 220 || (b - a).distance > 950) continue;
    final axis = Rect.fromPoints(a, b);
    bool covers(Rect r) =>
        r.deflate(16).contains(a) && r.deflate(16).contains(b);
    if (result.any(covers)) continue;
    for (final (i, r) in result.indexed) {
      if (r.longestSide > 1500 || r.shortestSide <= 720 ||
          !(r.contains(a) || r.contains(b)) ||
          !r.inflate(132).contains(a) || !r.inflate(132).contains(b)) {
        continue;
      }
      final bounds = r.expandToInclude(axis.inflate(112));
      final expanded = Rect.fromLTRB(
        math.max(0, bounds.left.floorToDouble()),
        math.max(0, bounds.top.floorToDouble()),
        math.min(tw.toDouble(), bounds.right.ceilToDouble()),
        math.min(th.toDouble(), bounds.bottom.ceilToDouble()),
      );
      final area = expanded.width * expanded.height;
      final added = area - r.width * r.height;
      if (area > 4194304 || pixels + added > maxPixels) continue;
      result[i] = expanded;
      pixels += added;
      break;
    }
  }
  return result;
}
