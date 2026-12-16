part of 'pid_project.dart';

typedef _Wedge = ({int start, double center, int width, int height, bool facingRight});

typedef _Pocket = ({
  Offset center,
  int w,
  int h,
  int area,
  double taperX,
  double taperY,
  bool round,
  Rect bounds
});

List<PipeTrace> _ringedValveSymbols(
    List<_Pocket> pockets, Offset Function(double, double) toSheet) {
  final grid = <(int, int), List<_Pocket>>{};
  for (final p in pockets) {
    (grid[(p.center.dx ~/ 28, p.center.dy ~/ 28)] ??= []).add(p);
  }
  final found = <PipeTrace>[];
  for (final ring in pockets.where((p) => p.round)) {
    final x = ring.center.dx, y = ring.center.dy, gx = x ~/ 28, gy = y ~/ 28;
    final near = [
      for (var i = gx - 2; i <= gx + 2; i++)
        for (var j = gy - 2; j <= gy + 2; j++) ...grid[(i, j)] ?? const <_Pocket>[]
    ];
    for (final vertical in [false, true]) {
      final dia = vertical ? ring.h : ring.w, thick = vertical ? ring.w : ring.h;
      final sides = [
        <({double d, double cross, int l, int h, double taper})>[],
        <({double d, double cross, int l, int h, double taper})>[]
      ];
      for (final p in near) {
        if (p == ring || p.area > ring.area * .73) continue;
        final cx = p.center.dx - x, cy = p.center.dy - y;
        final d = vertical ? cy : cx, cross = vertical ? cx : cy;
        final l = vertical ? p.h : p.w, h = vertical ? p.w : p.h, fill = p.area / (l * h);
        if (cross.abs() > .27 * thick + 1 ||
            d.abs() < .53 * dia ||
            d.abs() > 1.55 * dia ||
            l / dia < .20 ||
            l / dia > 1 ||
            h / thick < .47 ||
            h / thick > 1.52 ||
            fill < .30 ||
            fill > .94) {
          continue;
        }
        final gap = d.abs() - dia / 2 - l / 2;
        if (gap < -.8 || gap > math.max(3, .27 * dia)) continue;
        sides[d > 0 ? 1 : 0].add(
            (d: d, cross: cross, l: l, h: h, taper: (vertical ? p.taperY : p.taperX) * d.sign));
      }
      PipeTrace? hit;
      for (final a in sides[0]) {
        for (final b in sides[1]) {
          if ((a.cross + b.cross).abs() > .30 * thick ||
              (a.d + b.d).abs() > .33 * dia + 1 ||
              math.min(a.l, b.l) / math.max(a.l, b.l) < .57 ||
              math.min(a.h, b.h) / math.max(a.h, b.h) < .62) {
            continue;
          }
          if (math.min(a.taper, b.taper) < -.06 || math.max(a.taper, b.taper) < .16) {
            // Threaded ends may subdivide the shoulders into small pockets.
            bool endMark(double shoulder) => near.any((p) {
                  if (p.area > ring.area * .22) return false;
                  final cx = p.center.dx - x, cy = p.center.dy - y;
                  final d = ((vertical ? cy : cx) - shoulder) * shoulder.sign;
                  return d > 0 && d < dia * 1.04 && (vertical ? cx : cy).abs() < thick * .82;
                });
            if (!endMark(a.d) || !endMark(b.d)) continue;
          }
          final u = a.d - a.l / 2 - 1, v = b.d + b.l / 2 + 1;
          Offset at(double along, double across) =>
              vertical ? toSheet(x + across, y + along) : toSheet(x + along, y + across);
          final first = at(u, a.cross),
              last = at(v, b.cross),
              half = math.max(thick, math.max(a.h, b.h)) / 2 + 1;
          final box = Rect.fromPoints(at(u, -half), at(v, half));
          hit = PipeTrace(first.dx, first.dy, last.dx, last.dy, TraceInk.symbol,
              PidInfo(kind: PidKind.valve, source: PidSource.candidate, evidence: box));
          break;
        }
        if (hit != null) break;
      }
      if (hit != null) {
        found.add(hit);
        break;
      }
    }
    if (found.length >= 500) break;
  }
  return found;
}

/// Find paired enclosed wedges on a straight process run. A raster symbol
/// establishes a candidate location, never the valve type, port DN or actuation.
List<PipeTrace> readRasterValveSymbols((Uint8List, int, int, int) input) {
  final (bytes, width, height, turns) = input;
  final raw = decodePidImage(bytes);
  final scale = math.min(1.0, 1700 / math.max(raw.width, raw.height));
  final page = scale == 1
      ? raw
      : img.copyResize(raw,
          width: math.max(1, (raw.width * scale).round()),
          height: math.max(1, (raw.height * scale).round()),
          interpolation: img.Interpolation.average);
  final w = page.width, h = page.height;
  if (w < 20 || h < 20) return [];
  final pixels = Uint8List(w * h);
  var dark = 0;
  for (final p in page) {
    final value = p.aNormalized < .5
        ? 255
        : ((.299 * p.rNormalized + .587 * p.gNormalized + .114 * p.bNormalized) * 255).round();
    pixels[p.y * w + p.x] = value;
    if (value < 100) dark++;
  }
  final stride = w + 1, sums = Uint32List((w + 1) * (h + 1));
  for (var y = 0; y < h; y++) {
    var sum = 0;
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      if (dark > w * h / 2) pixels[i] = 255 - pixels[i];
      sum += pixels[i];
      sums[(y + 1) * stride + x + 1] = sums[y * stride + x + 1] + sum;
    }
  }
  final luminance = Uint8List.fromList(pixels);
  // Bits 0 and 1 remain distinguishable after flood-filling paper with 2.
  for (var y = 0; y < h; y++) {
    final top = math.max(0, y - 13), bottom = math.min(y + 14, h);
    for (var x = 0; x < w; x++) {
      final left = math.max(0, x - 13), right = math.min(x + 14, w);
      final integral = sums[bottom * stride + right] -
          sums[top * stride + right] -
          sums[bottom * stride + left] +
          sums[top * stride + left];
      pixels[y * w + x] =
          (pixels[y * w + x] + 19) * (right - left) * (bottom - top) < integral ? 1 : 0;
    }
  }
  final byAxis = [<_Wedge>[], <_Wedge>[]];
  final pockets = <_Pocket>[];
  final queue = Uint32List(w * h);
  for (var i = 0; i < pixels.length; i++) {
    if (pixels[i] != 0) continue;
    int head = 0, tail = 1, minX = w, maxX = 0, minY = h, maxY = 0, sumX = 0, sumY = 0;
    queue[0] = i;
    pixels[i] = 2;
    while (head < tail) {
      final point = queue[head++], y = point ~/ w, x = point - y * w;
      sumX += x;
      sumY += y;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
      if (x > 0 && pixels[point - 1] == 0) {
        pixels[point - 1] = 2;
        queue[tail++] = point - 1;
      }
      if (x + 1 < w && pixels[point + 1] == 0) {
        pixels[point + 1] = 2;
        queue[tail++] = point + 1;
      }
      if (y > 0 && pixels[point - w] == 0) {
        pixels[point - w] = 2;
        queue[tail++] = point - w;
      }
      if (y + 1 < h && pixels[point + w] == 0) {
        pixels[point + w] = 2;
        queue[tail++] = point + w;
      }
    }
    final dx = maxX - minX + 1, dy = maxY - minY + 1;
    if (tail < 3 ||
        tail > 2400 ||
        dx < 2 ||
        dy < 2 ||
        dx > 72 ||
        dy > 72 ||
        minX == 0 ||
        maxX == w - 1 ||
        minY == 0 ||
        maxY == h - 1) {
      continue;
    }
    final fill = tail / (dx * dy);
    final cx = (minX + maxX) / 2, cy = (minY + maxY) / 2;
    final biasX = (sumX / tail - cx) / dx, biasY = (sumY / tail - cy) / dy;
    if (dx <= 48 && dy <= 48) {
      int l = 0, r = 0, t = 0, b = 0, outerX = 0, outerY = 0;
      for (var j = 0; j < tail; j++) {
        final q = queue[j], y = q ~/ w, x = q - y * w;
        if (x < minX + dx ~/ 2) l++;
        if (x > maxX - dx ~/ 2) r++;
        if (y < minY + dy ~/ 2) t++;
        if (y > maxY - dy ~/ 2) b++;
        if (x == minX || x == maxX) outerX++;
        if (y == minY || y == maxY) outerY++;
      }
      final round = math.min(dx, dy) >= 5 &&
          math.max(dx, dy) <= 30 &&
          dx / dy >= .69 &&
          dx / dy <= 1.43 &&
          fill >= .64 &&
          fill <= .91 &&
          math.max(biasX.abs(), biasY.abs()) <= .095 &&
          outerX / (2 * dy) <= .73 &&
          outerY / (2 * dx) <= .73;
      pockets.add((
        center: Offset(sumX / tail, sumY / tail),
        w: dx,
        h: dy,
        area: tail,
        taperX: (r - l) / math.max(1, math.max(l, r)),
        taperY: (b - t) / math.max(1, math.max(t, b)),
        bounds: Rect.fromLTWH(minX.toDouble(),minY.toDouble(),dx.toDouble(),dy.toDouble()),
        round: round
      ));
    }
    if (fill < .24 || fill > .84) continue;
    void candidate(
        int axis, double along, double across, int start, double mid, int width, int height) {
      if (along.abs() < .032 ||
          across.abs() > .13 ||
          width / height < .24 ||
          width / height > 1.8) {
        return;
      }
      byAxis[axis]
          .add((start: start, center: mid, width: width, height: height, facingRight: along < 0));
    }

    candidate(0, biasX, biasY, minX, cy, dx, dy);
    candidate(1, biasY, biasX, minY, cx, dy, dx);
  }
  Offset toSheet(double x, double y) {
    final u = x / w, v = y / h;
    return switch (turns % 4) {
      1 => Offset((1 - v) * width, u * height),
      2 => Offset((1 - u) * width, (1 - v) * height),
      3 => Offset(v * width, (1 - u) * height),
      _ => Offset(u * width, v * height)
    };
  }

  final hits = [..._ringedValveSymbols(pockets,toSheet),..._rectangularValveSymbols(pockets,pixels,luminance,w,h,toSheet)];
  for (var axis = 0; axis < 2; axis++) {
    final holes = byAxis[axis]..sort((a, b) => a.start.compareTo(b.start));
    // Index by the crosswise pixel row so dense labels do not yield an
    // all-pairs search across an entire sheet.
    final backwards = <int, List<_Wedge>>{};
    for (final wedge in holes.where((v) => !v.facingRight)) {
      (backwards[wedge.center.round()] ??= []).add(wedge);
    }
    bool follows(int from, double base, int direction, int count,
        {bool thin = true, int radius = 2}) {
      final y = base.round(), across = axis == 0 ? h : w, along = axis == 0 ? w : h;
      if (y < radius ||
          y + radius >= across ||
          from + direction * count < 0 ||
          from + direction * count >= along) {
        return false;
      }
      var support = 0, coverage = 0;
      for (var j = 1; j <= count; j++) {
        final x = from + direction * j;
        if (x < 0 || x >= along) return false;
        var supported = false;
        for (var s = -radius; s <= radius; s++) {
          final k = axis == 0 ? (y + s) * w + x : x * w + y + s;
          if (pixels[k] != 1) {
            // A pale pipe can share a shadow with the valve. Demand a
            // narrow dip relative to the paper on both sides of the axis.
            if (radius < 4 || s.abs() > 1) continue;
            final shift = (axis == 0 ? w : 1);
            final mid = k - s * shift;
            if (math.min(luminance[mid - radius * shift],
                luminance[mid + radius * shift]) - luminance[k] < 15) {
              continue;
            }
          }
          coverage++;
          if (s.abs() <= 1) supported = true;
        }
        if (supported) support++;
      }
      return support / count >= (thin ? .75 : .80) && (!thin || coverage / ((2 * radius + 1) * count) < .66);
    }

    for (final a in holes.where((v) => v.facingRight)) {
      final tolerance = math.max(1.1, a.height * .37).ceil();
      for (var row = a.center.round() - tolerance; row <= a.center.round() + tolerance; row++) {
        for (final b in backwards[row] ?? const <_Wedge>[]) {
          final wide = math.max(a.width, b.width);
          if (b.start - a.start > 72 * 5 + 4) break;
          final gap = b.start - a.start - a.width;
          if (gap < 0 ||
              gap > wide * 3.1 + 2 ||
              (a.center - b.center).abs() > math.max(1.1, .22 * math.max(a.height, b.height)) ||
              a.height / b.height < .6 ||
              a.height / b.height > 1.67 ||
              a.width / b.width < .55 ||
              a.width / b.width > 1.82) {
            continue;
          }
          final start = a.start - 1, end = b.start + b.width, mid = (a.center + b.center) / 2;
          final height = (a.height + b.height) / 2, count = (height * .85).round().clamp(4, 14);
          // A close-up also magnifies the printed stroke. Sample a wider
          // strip on large symbols, while requiring ink at the port centre.
          // A camera can spread the colour of the pipe across six or eight
          // pixels beside a large bow tie. Sample the neighbouring paper too
          // for a close pair of aligned wedges. Keep the centreline, broad
          // background and hatching checks on both sides.
          final closePair = gap <= wide * .6 &&
              (a.center - b.center).abs() <= height * .10 &&
              math.min(a.width, b.width) >= height * .45;
          final radius = height < 22
              ? 2
              : (height * (closePair ? .23 : .15)).round().clamp(3, 8);
          if (!follows(start, mid, -1, count, radius: radius) ||
              !follows(end, mid, 1, count, radius: radius)) {
            continue;
          }
          // Hatching along a wall has repeating enclosed triangles between
          // two long boundaries. Reject it if another rail continues on
          // both sides of the supposed valve.
          var doubleRail = false;
          final inspect = math.max(8, count);
          for (var shift = math.max(3, (height * .40).round());
              shift <= math.max(5, height * 1.2);
              shift++) {
            for (final side in [-shift, shift]) {
              if (follows(start, mid + side, -1, inspect, thin: false) &&
                  follows(end, mid + side, 1, inspect, thin: false)) {
                doubleRail = true;
              }
            }
            if (doubleRail) break;
          }
          if (doubleRail) continue;
          // Slanted hatching can wander between these rows on a camera
          // image. It stays broad outside both ends, while a pipe narrows.
          bool broadOutside(int from, int direction) {
            var wide = 0;
            final minSide = math.max(2, (height * .38).round()),
                maxSide = math.max(minSide, (height * .85).ceil());
            for (var j = 2; j < inspect + 2; j++) {
              final x = from + direction * j;
              if (x < 0 || x >= (axis == 0 ? w : h)) return false;
              var visible = false;
              for (var s = minSide; s <= maxSide && !visible; s++) {
                for (final y in [mid.round() - s, mid.round() + s]) {
                  if (y >= 0 &&
                      y < (axis == 0 ? h : w) &&
                      pixels[axis == 0 ? y * w + x : x * w + y] == 1) {
                    visible = true;
                  }
                }
              }
              if (visible) wide++;
            }
            return wide / inspect >= .82;
          }

          if (broadOutside(start, -1) && broadOutside(end, 1)) continue;
          Offset at(double u, double v) => axis == 0 ? toSheet(u, v) : toSheet(v, u);
          final left = at(start.toDouble(), mid), right = at(end.toDouble(), mid);
          final evidence = Rect.fromPoints(
              at(start.toDouble(), mid - height / 2 - 1), at(end.toDouble(), mid + height / 2 + 1));
          hits.add(PipeTrace(left.dx, left.dy, right.dx, right.dy, TraceInk.symbol,
              PidInfo(kind: PidKind.valve, evidence: evidence, source: PidSource.candidate)));
          if (hits.length >= 500) return mergeRasterValveSymbols(const [], hits);
        }
      }
    }
  }
  return mergeRasterValveSymbols(const [], hits);
}

List<PipeTrace> mergeRasterValveSymbols(List<PipeTrace> parts, List<PipeTrace> candidates) {
  final out = [...parts];
  final occupied = parts
      .where(
          (p) => !{PidKind.pipe, PidKind.instrumentLine, PidKind.flowArrow}.contains(p.info.kind))
      .toList();
  for (final candidate in candidates) {
    final box = candidate.info.evidence!, center = box.center;
    if (occupied.any((p) =>
        p.info.evidence?.contains(center) == true ||
        pointDistance(center, p) <= math.max(3.0, box.shortestSide * .55))) {
      continue;
    }
    out.add(candidate);
    occupied.add(candidate);
  }
  return out;
}
