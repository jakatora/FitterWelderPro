import 'dart:math' as math;
import 'dart:typed_data';
import 'pid_info.dart';

import 'package:image/image.dart' as img;

const maxDrawingBytes = 16 * 1024 * 1024;

enum TraceInk { red, ochre, manual, monochrome, symbol, blue, green, olive }

class PipeTrace {
  const PipeTrace(this.x1, this.y1, this.x2, this.y2, this.ink, [this.info = const PidInfo()]);
  final PidInfo info;
  PipeTrace withInfo(PidInfo value) => PipeTrace(x1, y1, x2, y2, ink, value);
  Map<String, dynamic> toJson() => {
        'line': [x1, y1, x2, y2],
        'ink': ink.name,
        ...info.toJson()
      };
  factory PipeTrace.read(Map m) {
    final p = (m['line'] as List).cast<num>();
    return PipeTrace(p[0].toDouble(), p[1].toDouble(), p[2].toDouble(), p[3].toDouble(),
        TraceInk.values.byName(m['ink'] ?? 'manual'), PidInfo.read(m));
  }
  final double x1, y1, x2, y2;
  final TraceInk ink;
  double get length => math.sqrt(math.pow(x2 - x1, 2) + math.pow(y2 - y1, 2));
}

class PidDrawing {
  const PidDrawing(this.width, this.height, this.preview, this.traces,
      [this.detail, this.unconfirmedLines = const [], this.requireLineEvidence = false]);
  final int width, height;
  final Uint8List preview;
  final List<PipeTrace> traces;
  final Uint8List? detail;
  final List<PipeTrace> unconfirmedLines;
  // Transient only, during photo analysis. Manual and saved marks are unchanged.
  final bool requireLineEvidence;
  Uint8List get displayImage => detail ?? preview;
}

img.Image decodePidImage(Uint8List bytes) {
  if (bytes.length > maxDrawingBytes) throw const FormatException('size');
  if (bytes.length < 8) throw const FormatException('format');
  final img.Decoder decoder;
  if (bytes[0] == 0xff && bytes[1] == 0xd8) {
    decoder = img.JpegDecoder();
  } else if (bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4e && bytes[3] == 0x47) {
    decoder = img.PngDecoder();
  } else {
    throw const FormatException('format');
  }
  final info = decoder.startDecode(bytes);
  if (info == null) throw const FormatException('format');
  if (info.width * info.height > 20000000) {
    throw const FormatException('size');
  }
  final raw = decoder.decodeFrame(0);
  if (raw == null) throw const FormatException('format');
  return img.bakeOrientation(raw);
}

PidDrawing readPidDrawing(Uint8List bytes) {
  final oriented = decodePidImage(bytes);
  final scale = math.min(1.0, 1024 / math.max(oriented.width, oriented.height));
  final image = scale == 1
      ? oriented
      : img.copyResize(oriented,
          width: math.max(1, (oriented.width * scale).round()),
          height: math.max(1, (oriented.height * scale).round()),
          interpolation: img.Interpolation.average);
  final rgb = image.convert(format: img.Format.uint8, numChannels: 4);
  final w = rgb.width, h = rgb.height;
  final mask = Uint8List(w * h);
  var colored = 0, dark = 0, darkInk = 0;
  for (final p in rgb) {
    if (p.a < 180) continue;
    final dim = p.r < 120 && p.g < 120 && p.b < 120;
    if (dim) dark++;
    final rg = p.r - p.g, gb = p.g - p.b;
    if (rg >= 21 && rg > gb * 1.7) {
      mask[p.y * w + p.x] = TraceInk.red.index + 1;
    } else if (rg >= 8 && gb >= 4 && rg + gb >= 16) {
      mask[p.y * w + p.x] = TraceInk.ochre.index + 1;
    } else if (rg.abs() < 12 && gb >= 18 && p.r - p.b >= 18) {
      mask[p.y * w + p.x] = TraceInk.olive.index + 1;
    } else if (p.b - p.r >= 36 && p.b - p.g >= 12) {
      mask[p.y * w + p.x] = TraceInk.blue.index + 1;
    } else if (p.g - p.r >= 33 && p.g - p.b >= 13) {
      mask[p.y * w + p.x] = TraceInk.green.index + 1;
    }
    if (mask[p.y * w + p.x] != 0) {
      colored++;
      if (dim) darkInk++;
    }
  }
  // In a dark, heavily tinted scene the colour detector classifies the
  // background itself as ink. Defer those edges to the label pass. A warm
  // sheet or a grey scan alone does not meet both conditions.
  final requireEvidence = colored > w * h * .50 && darkInk > w * h * .35;
  final monochrome = colored < math.max(w, h) * .35 && dark > 0 && dark < w * h * .30;
  if (monochrome) {
    for (final p in rgb) {
      mask[p.y * w + p.x] =
          p.a >= 180 && p.r < 120 && p.g < 120 && p.b < 120 ? TraceInk.monochrome.index + 1 : 0;
    }
  }
  final candidates = <PipeTrace>[];
  for (final horizontal in [true, false]) {
    final along = horizontal ? w : h, across = horizontal ? h : w;
    final minRun = math.max(15, (math.max(w, h) * (monochrome ? .055 : .026)).round());
    final stride = horizontal ? w : 1;
    for (final slope in [0.0, -.026, .026, -.052, .052]) {
      final shift = List.generate(along, (i) => (slope * i).round());
      final limit = shift.last.abs();
      for (int base = -limit; base < across + limit; base++) {
        int start = 0, last = -1, hits = 0, color = 0;
        void flush() {
          if (hits < minRun * .70 || last - start + 1 < minRun || hits < (last - start + 1) * .70) {
            return;
          }
          final a = start.toDouble(), b = last.toDouble();
          final c = (base + shift[start]).toDouble(), d = (base + shift[last]).toDouble();
          if (monochrome &&
              (base < 3 ||
                  base > across - 4 ||
                  (last - start > .90 * along && (base < across * .1 || base > across * .9)))) {
            return;
          }
          final ink = TraceInk.values[color - 1];
          candidates.add(horizontal ? PipeTrace(a, c, b, d, ink) : PipeTrace(c, a, d, b, ink));
        }

        for (int i = 0; i < along; i++) {
          final j = base + shift[i];
          if (j < 0 || j >= across) continue;
          final idx = horizontal ? j * w + i : i * w + j;
          final pixel = mask[idx];
          if (pixel == 0) continue;
          // A broad coloured patch is unlikely to be a process line.
          if ((j >= 6 && mask[idx - 6 * stride] == pixel) ||
              (j + 6 < across && mask[idx + 6 * stride] == pixel)) {
            continue;
          }
          if (last >= 0 && (i - last > 4 || pixel != color)) {
            flush();
            hits = 0;
          }
          if (hits == 0) {
            start = i;
            color = pixel;
          }
          last = i;
          hits++;
        }
        flush();
      }
    }
  }
  candidates.sort((a, b) => b.length.compareTo(a.length));
  final kept = <PipeTrace>[];
  // A pair of continuous coloured lines can be closer than the width
  // tolerance for one stroke. Check for paper *between* inked edges.
  bool hasGap(bool horizontal, int along, int left, int right, int ink) {
    final lo = math.min(left, right), hi = math.max(left, right);
    if (hi - lo < 2) return false;
    int at(int across) => mask[horizontal ? across * w + along : along * w + across];
    if (at(lo) != ink || at(hi) != ink) return false;
    for (var i = lo + 1; i < hi; i++) {
      if (at(i) == 0) return true;
    }
    return false;
  }

  for (final line in candidates) {
    final horizontal = (line.x2 - line.x1).abs() > (line.y2 - line.y1).abs();
    bool covered(PipeTrace other) {
      if (horizontal != ((other.x2 - other.x1).abs() > (other.y2 - other.y1).abs())) {
        return false;
      }
      final a = horizontal ? line.x1 : line.y1, b = horizontal ? line.x2 : line.y2;
      final c = horizontal ? other.x1 : other.y1, d = horizontal ? other.x2 : other.y2;
      final lo = math.max(a, c), hi = math.min(b, d);
      if (hi - lo < (b - a) * .55) return false;
      final mid = (lo + hi) / 2;
      double cross(PipeTrace t, double at) => horizontal
          ? t.y1 + (at - t.x1) * (t.y2 - t.y1) / (t.x2 - t.x1)
          : t.x1 + (at - t.y1) * (t.x2 - t.x1) / (t.y2 - t.y1);
      if (other.ink == line.ink) {
        final distance = (cross(line, mid) - cross(other, mid)).abs();
        if (distance >= 6) return false;
        if (monochrome || distance < 1.5) return true;
        var gaps = 0;
        for (final f in [.1, .3, .5, .7, .9]) {
          final x = (lo + (hi - lo) * f).roundToDouble();
          if (hasGap(horizontal, x.toInt(), cross(line, x).round(),
              cross(other, x).round(), line.ink.index + 1)) {
            gaps++;
          }
        }
        return gaps < 3;
      }
      // JPEG chroma bleed can produce a second ochre rim on red ink.
      // Only suppress it if the two strokes share ink with no paper gap.
      if ((cross(line, mid) - cross(other, mid)).abs() > 3) return false;
      for (final f in [.2, .5, .8]) {
        final x = (lo + (hi - lo) * f).round();
        final y1 = cross(line, x.toDouble()).round();
        final y2 = cross(other, x.toDouble()).round();
        if ((y1 - y2).abs() > 3) return false;
        for (int y = math.min(y1,y2); y <= math.max(y1,y2); y++) {
          if (mask[horizontal ? y * w + x : x * w + y] == 0) return false;
        }
      }
      return true;
    }

    if (!kept.any(covered)) kept.add(line);
    if (kept.length >= 400) break;
  }
  // Different slope passes can pick up opposite ends of one sloping
  // stroke. Trim only the shared pixels. Do not span gaps, merge paths,
  // or trim the ends of two lines meeting at an angle.
  if (!monochrome && !requireEvidence) {
    for (var i = 1; i < kept.length; i++) {
      final line = kept[i];
      final horizontal = (line.x2 - line.x1).abs() > (line.y2 - line.y1).abs();
      double start(PipeTrace t) => horizontal ? t.x1 : t.y1;
      double end(PipeTrace t) => horizontal ? t.x2 : t.y2;
      double cross(PipeTrace t, double x) {
        final f = (x - start(t)) / (end(t) - start(t));
        return horizontal ? t.y1 + (t.y2 - t.y1) * f : t.x1 + (t.x2 - t.x1) * f;
      }
      var lo = start(line), hi = end(line);
      for (var j = 0; j < i; j++) {
        final prev = kept[j];
        if (prev.ink != line.ink || end(prev) - start(prev) < 12 ||
            horizontal != ((prev.x2 - prev.x1).abs() > (prev.y2 - prev.y1).abs())) {
          continue;
        }
        final left = math.max(lo, start(prev)), right = math.min(hi, end(prev));
        if (right - left < 12 || (left != lo && right != hi)) continue;
        final x = cross(line, left) - cross(prev, left);
        final y = cross(line, right) - cross(prev, right);
        if (x.abs() > 3 || y.abs() > 3 ||
            (x - y).abs() > math.min(2.5, (right - left) * .04)) {
          continue;
        }
        var separate = false;
        for (final f in [.1, .3, .5, .7, .9]) {
          final pos = (left + (right - left) * f).roundToDouble();
          if (hasGap(horizontal, pos.toInt(), cross(line, pos).round(),
              cross(prev, pos).round(), line.ink.index + 1)) {
            separate = true;
            break;
          }
        }
        if (separate) continue;
        if (left == lo) {
          lo = right;
        } else {
          hi = left;
        }
      }
      if (hi - lo < 7) {
        kept.removeAt(i--);
      } else if (lo != start(line) || hi != end(line)) {
        kept[i] = horizontal
            ? PipeTrace(lo, cross(line, lo), hi, cross(line, hi), line.ink)
            : PipeTrace(cross(line, lo), lo, cross(line, hi), hi, line.ink);
      }
    }
  }
  // Blue and green are also common for handwritten marks and label underlines.
  // A meeting with another run supports retaining the geometry; connectivity
  // is decided separately. Keep isolated strokes for the label pass.
  bool supported(PipeTrace t) {
    if (t.ink != TraceInk.blue && t.ink != TraceInk.green) return true;
    final horizontal = (t.x2 - t.x1).abs() > (t.y2 - t.y1).abs();
    for (final u in kept) {
      final vertical = (u.x2 - u.x1).abs() < (u.y2 - u.y1).abs();
      if (vertical != horizontal) continue;
      final h = horizontal ? t : u, v = horizontal ? u : t;

      final b = (h.y2 - h.y1) / (h.x2 - h.x1), a = (v.x2 - v.x1) / (v.y2 - v.y1);
      final x = (v.x1 + a * (h.y1 - b * h.x1 - v.y1)) / (1 - a * b), y = h.y1 + b * (x - h.x1);
      if (x >= h.x1 - 5 && x <= h.x2 + 5 && y >= v.y1 - 5 && y <= v.y2 + 5) return true;
    }
    return false;
  }

  final confirmed = <PipeTrace>[], isolated = <PipeTrace>[];
  final anchored = <PipeTrace>{};
  final diagonals = <PipeTrace>[];
  if (!monochrome) {
    // Check the actual ink between ends: proximity alone cannot establish a pipe.
    bool inkAt(double x, double y, int color) {
      final i = x.round(), j = y.round();
      return i >= 0 && i < w && j >= 0 && j < h && mask[j * w + i] == color;
    }

    bool followsInk(PipeTrace line) {
      final dx = line.x2 - line.x1, dy = line.y2 - line.y1;
      final distance = line.length, nx = -dy / distance, ny = dx / distance;
      final count = (distance / 2).ceil(), color = line.ink.index + 1;
      bool narrowInk(double fraction) {
        final x = line.x1 + dx * fraction, y = line.y1 + dy * fraction;
        return (inkAt(x, y, color) ||
                inkAt(x + 1.5 * nx, y + 1.5 * ny, color) ||
                inkAt(x - 1.5 * nx, y - 1.5 * ny, color)) &&
            !(inkAt(x + 5 * nx, y + 5 * ny, color) && inkAt(x - 5 * nx, y - 5 * ny, color));
      }

      if (!narrowInk(.5) || !narrowInk(.25) || !narrowInk(.75)) return false;
      var misses = 0, consecutive = 0;
      for (var i = 1; i < count; i++) {
        if (narrowInk(i / count)) {
          consecutive = 0;
        } else {
          if (++consecutive > 2 || ++misses > count * .08) return false;
        }
      }
      return true;
    }

    final endpoints = [
      for (final t in kept) ...[(t, t.x1, t.y1), (t, t.x2, t.y2)]
    ];
    for (var i = 0; i < endpoints.length && kept.length + diagonals.length < 400; i++) {
      final (a, ax, ay) = endpoints[i];
      for (var j = i + 1; j < endpoints.length && kept.length + diagonals.length < 400; j++) {
        final (b, bx, by) = endpoints[j];
        if (a == b || a.ink != b.ink) continue;
        final dx = (ax - bx).abs(), dy = (ay - by).abs();
        if (math.min(dx, dy) < 12 || math.min(dx, dy) < math.max(dx, dy) * .30) continue;
        final segment =
            ax < bx ? PipeTrace(ax, ay, bx, by, a.ink) : PipeTrace(bx, by, ax, ay, a.ink);
        if (!followsInk(segment)) continue;
        if (diagonals.any((d) =>
            d.ink == segment.ink &&
            (d.x1 - segment.x1).abs() < 6 &&
            (d.y1 - segment.y1).abs() < 6 &&
            (d.x2 - segment.x2).abs() < 6 &&
            (d.y2 - segment.y2).abs() < 6)) {
          continue;
        }
        anchored.addAll([a, b]);
        diagonals.add(segment);
      }
    }
  }
  for (final line in kept) {
    (anchored.contains(line) || supported(line) ? confirmed : isolated).add(line);
  }
  confirmed.addAll(diagonals);
  if (requireEvidence) {
    return PidDrawing(w, h, img.encodePng(rgb), const [], null,
        [...confirmed, ...isolated], true);
  }
  return PidDrawing(w, h, img.encodePng(rgb), confirmed, null, isolated);
}
