import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';
import 'package:image/image.dart' as img;
import 'pid_reader.dart';
import 'pid_info.dart';

typedef PidSymbolMatch = ({Rect region, double score, int turns});

/// Local, user-initiated comparison on a single drawing. Coordinates remain in
/// the drawing's space. Matching the printed silhouette does not establish a
/// catalogue number, line connection, diameter or direction of flow.
List<PidSymbolMatch> findSimilarPidSymbols((Uint8List, int, int, Rect) input) {
  final (bytes, sheetWidth, sheetHeight, selection) = input;
  if (sheetWidth < 1 || sheetHeight < 1 || selection.isEmpty) return [];
  final image = decodePidImage(bytes);
  final scale = math.min(1.0, 1050 / math.max(image.width, image.height));
  final page = scale == 1
      ? image
      : img.copyResize(image,
          width: math.max(1, (image.width * scale).round()),
          height: math.max(1, (image.height * scale).round()),
          interpolation: img.Interpolation.average);
  final w = page.width,
      h = page.height,
      sx = w / sheetWidth,
      sy = h / sheetHeight;
  final left = (selection.left * sx).floor().clamp(0, w - 1),
      top = (selection.top * sy).floor().clamp(0, h - 1);
  final right = (selection.right * sx).ceil().clamp(left + 1, w),
      bottom = (selection.bottom * sy).ceil().clamp(top + 1, h);
  final tw = right - left, th = bottom - top;
  if (math.min(tw, th) < 5 || math.max(tw, th) > 140) return [];
  final gray = Uint8List(w * h);
  var dark = 0, sampled = 0;
  for (final px in page) {
    final v = ((px.r * 77 + px.g * 150 + px.b * 29) / 256).round(),
        i = px.y * w + px.x;
    gray[i] = v;
    if (i % 31 == 0) {
      sampled++;
      if (v < 110) dark++;
    }
  }
  final inverted = dark * 2 > sampled;
  final stride = w + 1, plane = (h + 1) * stride;
  final sums = Uint32List(plane), squares = Float64List(plane);
  for (var y = 0; y < h; y++) {
    var total = 0;
    for (var x = 0; x < w; x++) {
      final i = y * w + x, v = inverted ? 255 - gray[i] : gray[i];
      gray[i] = v;
      total += v;
      sums[(y + 1) * stride + x + 1] = sums[y * stride + x + 1] + total;
    }
  }
  final ink = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    final y0 = math.max(0, y - 12), y1 = math.min(h, y + 13);
    for (var x = 0; x < w; x++) {
      final x0 = math.max(0, x - 12), x1 = math.min(w, x + 13);
      final mean = (sums[y1 * stride + x1] -
              sums[y0 * stride + x1] -
              sums[y1 * stride + x0] +
              sums[y0 * stride + x0]) /
          ((x1 - x0) * (y1 - y0));
      ink[y * w + x] =
          ((mean - gray[y * w + x]) * 2.2 + 20).round().clamp(0, 255);
    }
  }
  // Summed-area moments make the exact normalized correlation inexpensive
  // after the three contrasting sample pairs have rejected empty paper.
  for (var y = 0; y < h; y++) {
    var total = 0, totalSq = 0;
    for (var x = 0; x < w; x++) {
      final v = ink[y * w + x];
      total += v;
      totalSq += v * v;
      sums[(y + 1) * stride + x + 1] = sums[y * stride + x + 1] + total;
      squares[(y + 1) * stride + x + 1] = squares[y * stride + x + 1] + totalSq;
    }
  }
  final raw = <PidSymbolMatch>[];
  for (var q = 0; q < 4; q++) {
    for (final factor in [.87, 1.0, 1.13]) {
      final rw = q.isOdd ? th : tw, rh = q.isOdd ? tw : th;
      final pw = math.max(4, (rw * factor).round()),
          ph = math.max(4, (rh * factor).round()),
          n = pw * ph;
      if (pw > w || ph > h) continue;
      final values = Uint8List(n);
      var sum = 0, sq = 0;
      for (var y = 0; y < ph; y++) {
        for (var x = 0; x < pw; x++) {
          final rx = ((x + .5) * rw / pw - .5).clamp(0.0, rw - 1.0),
              ry = ((y + .5) * rh / ph - .5).clamp(0.0, rh - 1.0);
          final (u, v) = switch (q) {
            0 => (rx, ry),
            1 => (ry, th - 1.0 - rx),
            2 => (tw - 1.0 - rx, th - 1.0 - ry),
            _ => (tw - 1.0 - ry, rx)
          };
          final x0 = u.floor().clamp(0, tw - 1),
              y0 = v.floor().clamp(0, th - 1),
              x1 = math.min(tw - 1, x0 + 1),
              y1 = math.min(th - 1, y0 + 1);
          final dx = u - x0, dy = v - y0;
          final a = ink[(top + y0) * w + left + x0] * (1 - dx) +
              ink[(top + y0) * w + left + x1] * dx;
          final b = ink[(top + y1) * w + left + x0] * (1 - dx) +
              ink[(top + y1) * w + left + x1] * dx;
          final k = (a * (1 - dy) + b * dy).round();
          values[y * pw + x] = k;
          sum += k;
          sq += k * k;
        }
      }
      final energy = sq - sum * sum / n;
      if (energy / n < 140) continue;
      final indices = List<int>.generate(n, (i) => i)
        ..sort((a, b) => values[b].compareTo(values[a]));
      final high = <int>[], low = <int>[];
      void spread(List<int> list, Iterable<int> ordered) {
        for (final i in ordered) {
          if (list.every((j) =>
              ((i % pw) - (j % pw)).abs() + ((i ~/ pw) - (j ~/ pw)).abs() >
              math.max(2, math.min(pw, ph) ~/ 3))) {
            list.add(i);
            if (list.length == 3) return;
          }
        }
      }

      spread(high, indices);
      spread(low, indices.reversed);
      if (high.length < 3 ||
          low.length < 3 ||
          values[high.last] - values[low.last] < 35) {
        continue;
      }
      final hi = high.map((i) => (i ~/ pw) * w + i % pw).toList(),
          lo = low.map((i) => (i ~/ pw) * w + i % pw).toList();
      final offsets = <int>[], weights = <int>[];
      final step = math.max(1, (math.sqrt(n / 64)).floor());
      var sampleSum = 0, sampleSquares = 0;
      for (var y = step ~/ 2; y < ph; y += step) {
        for (var x = step ~/ 2; x < pw; x += step) {
          final value = values[y * pw + x];
          offsets.add(y * w + x);
          weights.add(value);
          sampleSum += value;
          sampleSquares += value * value;
        }
      }
      final count = offsets.length,
          sampleEnergy = sampleSquares - sampleSum * sampleSum / count;
      final tileBest = <(int, int), PidSymbolMatch>{};
      for (var y = 0; y <= h - ph; y++) {
        for (var x = 0; x <= w - pw; x++) {
          final base = y * w + x;
          final d0 = ink[base + hi[0]] - ink[base + lo[0]],
              d1 = ink[base + hi[1]] - ink[base + lo[1]],
              d2 = ink[base + hi[2]] - ink[base + lo[2]];
          if (d0 + d1 + d2 < 88 || math.max(d0, math.max(d1, d2)) < 35) {
            continue;
          }
          if (step > 1 && sampleEnergy > count * 80) {
            var a = 0, a2 = 0, ab = 0;
            for (var j = 0; j < count; j++) {
              final v = ink[base + offsets[j]];
              a += v;
              a2 += v * v;
              ab += v * weights[j];
            }
            final cross = ab - a * sampleSum / count;
            if (cross <= 0 ||
                cross * cross < .18 * sampleEnergy * (a2 - a * a / count)) {
              continue;
            }
          }
          final tl = y * stride + x,
              tr = tl + pw,
              bl = tl + ph * stride,
              br = bl + pw;
          final total = sums[br] - sums[bl] - sums[tr] + sums[tl];
          final variance = squares[br] -
              squares[bl] -
              squares[tr] +
              squares[tl] -
              total * total / n;
          if (variance / n < 120) continue;
          var product = 0, index = 0;
          for (var yy = 0; yy < ph; yy++) {
            final row = base + yy * w;
            for (var xx = 0; xx < pw; xx++) {
              product += values[index++] * ink[row + xx];
            }
          }
          final score =
              (product - sum * total / n) / math.sqrt(energy * variance);
          if (score < .60) continue;
          final region = Rect.fromLTWH(x / sx, y / sy, pw / sx, ph / sy);
          if ((region.center.dx - selection.center.dx).abs() <
                  (region.width + selection.width) * .32 &&
              (region.center.dy - selection.center.dy).abs() <
                  (region.height + selection.height) * .32) {
            continue;
          }
          final cell = (x ~/ math.max(4, pw ~/ 3), y ~/ math.max(4, ph ~/ 3));
          if (score > (tileBest[cell]?.score ?? 0)) {
            tileBest[cell] = (region: region, score: score, turns: q);
          }
        }
      }
      raw.addAll(tileBest.values);
    }
  }
  raw.sort((a, b) => b.score.compareTo(a.score));
  final result = <PidSymbolMatch>[];
  for (final candidate in raw) {
    final r = candidate.region;
    if (result.any((v) =>
        (v.region.center.dx - r.center.dx).abs() <
            .52 * (v.region.width + r.width) / 2 &&
        (v.region.center.dy - r.center.dy).abs() <
            .52 * (v.region.height + r.height) / 2)) {
      continue;
    }
    result.add(candidate);
    if (result.length >= 24) break;
  }
  return result;
}

/// Propose only the source symbol's axis and broad category. Identifiers and
/// process data belong to the new location and need their own evidence.
PipeTrace similarPidCandidate(
    PipeTrace source, Rect original, PidSymbolMatch match) {
  Offset place(double x, double y) {
    final u = (x - original.center.dx) / original.width,
        v = (y - original.center.dy) / original.height;
    final (a, b) = switch (match.turns % 4) {
      0 => (u, v),
      1 => (-v, u),
      2 => (-u, -v),
      _ => (v, -u)
    };
    return match.region.center +
        Offset(a * match.region.width, b * match.region.height);
  }

  final a = place(source.x1, source.y1), b = place(source.x2, source.y2);
  return PipeTrace(
      a.dx,
      a.dy,
      b.dx,
      b.dy,
      TraceInk.symbol,
      PidInfo(
          kind: source.info.kind,
          evidence: match.region,
          source: PidSource.candidate));
}
