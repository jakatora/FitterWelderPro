import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

part 'iso_offset_lines.dart';
part 'iso_arrow_lines.dart';
part 'iso_compact_arrows.dart';
part 'iso_detail_windows.dart';
part 'iso_tee_lines.dart';
part 'iso_header_drop.dart';
part 'iso_terminal_bend.dart';
part 'iso_valve_chain.dart';

/// Visual evidence only. A dark point on a pipe, crossing, or text stroke
/// is insufficient. A thin stroke must reach both round ends. Only a
/// verified centre label may interrupt that stroke.
typedef IsoDotLine = ({Offset a, Offset b});

// A single threshold would turn a shadow into one solid stroke.
// Only boost faint ink on bright, evenly lit sheets.
({int threshold, bool shaded}) _inkThreshold(Uint8List rgba) {
  const fallback = 180;
  final histogram = Uint32List(256);
  var count = 0;
  for (int p = 0; p < rgba.length; p += 31 * 4) {
    if (rgba[p + 3] <= 200) continue;
    histogram[(rgba[p] + rgba[p + 1] + rgba[p + 2]) ~/ 3]++;
    count++;
  }
  if (count < 256) return (threshold: fallback, shaded: false);
  int level(double fraction) {
    var remaining = (count * fraction).ceil();
    for (var i = 0; i < histogram.length; i++) {
      remaining -= histogram[i];
      if (remaining <= 0) return i;
    }
    return 255;
  }

  final ink = level(.005);
  final paper = level(.5);
  final contrast = paper - ink;
  if (paper < 225 || contrast < 36 || paper - level(.1) > 24) {
    return (threshold: fallback, shaded: level(.1) < 200);
  }
  return (
    threshold: math.max(fallback, math.min(220, (ink + contrast * .375).round())),
    shaded: false,
  );
}

// Sample an upper quartile of opaque pixels in each patch to estimate
// the paper under the ink. A shadow may only LOWER the ink threshold.
// Keep the original pixel grid for the two dots, extensions and OCR.
Uint8List _inkMask(Uint8List rgba, int w, int h) {
  final exposure = _inkThreshold(rgba);
  final mask = Uint8List(w * h);
  final step = exposure.shaded ? 32 : math.max(w, h);
  final histogram = Uint16List(256);
  for (int top = 0; top < h; top += step) {
    final bottom = math.min(top + step, h);
    for (int left = 0; left < w; left += step) {
      final right = math.min(left + step, w);
      int threshold = exposure.threshold;
      if (exposure.shaded) {
        histogram.fillRange(0, 256, 0);
        var count = 0;
        for (int y = top; y < bottom; y += 3) {
          for (int x = left; x < right; x += 3) {
            final i = (y * w + x) * 4;
            if (rgba[i + 3] <= 200) continue;
            histogram[(rgba[i] + rgba[i + 1] + rgba[i + 2]) ~/ 3]++;
            count++;
          }
        }
        if (count >= 12) {
          var rank = (count + 3) ~/ 4;
          for (int paper = 255; paper >= 70; paper--) {
            rank -= histogram[paper];
            if (rank <= 0) {
              threshold = math.min(threshold, (paper * .72).round());
              break;
            }
          }
        }
      }
      final limit = threshold * 3;
      for (int y = top; y < bottom; y++) {
        for (int x = left; x < right; x++) {
          final p = y * w + x;
          final i = p * 4;
          if (rgba[i + 3] > 200 && rgba[i] + rgba[i + 1] + rgba[i + 2] < limit) {
            mask[p] = 1;
          }
        }
      }
    }
  }
  return mask;
}

/// A dimension and the two extension strokes leading back to the pipe.
/// Both pairs are in the same raster coordinates. Never measure mm here.
typedef IsoSheetLines = ({
  List<IsoDotLine> lines,
  Map<IsoDotLine, IsoDotLine> pipes,
});

IsoSheetLines inspectIsoSheet(({Uint8List rgba, int width, int height}) photo) {
  final pipes = <IsoDotLine, IsoDotLine>{};
  final lines = _detectLines(photo, pipes);
  return (lines: lines, pipes: pipes);
}

typedef IsoGap = ({double halfWidth, double shift, IsoDotLine pipe, bool compact});
typedef _PrintGap = ({double halfWidth, double shift, bool blank});
typedef IsoOffsetPath = ({Set<IsoDotLine> legs, IsoDotLine pipe});
typedef IsoInspection = ({
  IsoSheetLines sheet,
  Map<IsoDotLine, IsoGap> gaps,
  List<IsoOffsetPath> offsets,
  List<Rect> angleLabels
});

/// Broken strokes remain candidates until a rectified strip contains a
/// dimension. Never publish an empty gap as a measurement.
IsoInspection inspectIsoLabels(
    ({Uint8List rgba, int width, int height}) photo,
    {Set<IsoDotLine>? headerEnds, List<IsoDotLine>? outletStarts,
    Map<IsoDotLine, IsoDotLine>? blankSpans,
    Map<IsoDotLine, Rect>? partialLabels}) {
  final pipes = <IsoDotLine, IsoDotLine>{};
  final gaps = <IsoDotLine, IsoGap>{};
  final angleLabels = <Rect>[];
  final offsets = <IsoOffsetPath>[];
  final lines = _detectLines(photo, pipes, gaps, angleLabels, offsets,
      outletStarts, blankSpans, partialLabels, headerEnds);
  return (
    sheet: (lines: lines, pipes: pipes),
    gaps: gaps,
    offsets: offsets,
    angleLabels: angleLabels
  );
}

List<IsoDotLine> isoDotLines(({Uint8List rgba, int width, int height}) photo) =>
    _detectLines(photo, null);

List<IsoDotLine> _detectLines(({Uint8List rgba, int width, int height}) photo,
    Map<IsoDotLine, IsoDotLine>? pipes,
    [Map<IsoDotLine, IsoGap>? gaps,
    List<Rect>? angleLabels,
    List<IsoOffsetPath>? offsets, List<IsoDotLine>? outletStarts,
    Map<IsoDotLine, IsoDotLine>? blankSpans,
    Map<IsoDotLine, Rect>? partialLabels, Set<IsoDotLine>? headerEnds]) {
  final w = photo.width, h = photo.height;
  if (w < 64 || h < 64 || w * h > 4194304 || photo.rgba.length != w * h * 4) {
    return [];
  }
  final mask = _inkMask(photo.rgba, w, h);
  final dots = <Offset>[];
  final radii = <int>[];
  List<int> ring(double r) => List.generate(16, (i) {
        final angle = i * math.pi / 8;
        return (math.sin(angle) * r).round() * w +
            (math.cos(angle) * r).round();
      });
  search:
  for (final radius in [6, 5, 4, 3]) {
    final inner = ring(radius * .74), outer = ring(radius * 1.42);
    final edge = radius * 2 + 1;
    for (int y = edge; y < h - edge; y++) {
      for (int x = edge; x < w - edge; x++) {
        final p = y * w + x;
        if (mask[p] == 0 ||
            mask[p - radius + 1] == 0 ||
            mask[p + radius - 1] == 0 ||
            mask[p - (radius - 1) * w] == 0 ||
            mask[p + (radius - 1) * w] == 0) {
          continue;
        }
        var dark = 0;
        for (final offset in inner) {
          dark += mask[p + offset];
        }
        if (dark < 15) continue;
        var border = 0;
        for (final offset in outer) {
          border += mask[p + offset];
        }
        if (border > 5) continue;
        final point = Offset(x.toDouble(), y.toDouble());
        // Perspective can bring two small ends closer than eight pixels.
        // Suppress repeated detections of the same ink disc by its footprint.
        var duplicate = false;
        for (var i = 0; i < dots.length; i++) {
          final spacing = math.min(8, radii[i] + radius);
          if ((dots[i] - point).distanceSquared < spacing * spacing) {
            duplicate = true;
            break;
          }
        }
        if (duplicate) continue;
        dots.add(point);
        radii.add(radius);
        if (dots.length >= 240) break search;
      }
    }
  }
  bool dark(Offset point) {
    final x = point.dx.round(), y = point.dy.round();
    return x >= 0 && x < w && y >= 0 && y < h && mask[y * w + x] == 1;
  }

  final lines = <IsoDotLine>[];
  final breaks = <IsoDotLine, _PrintGap>{};
  final drops = <IsoDotLine, IsoDotLine>{};
  final chainPipes = <IsoDotLine, IsoDotLine>{};
  final compact = <IsoDotLine>{};
  for (int i = 0; i < dots.length; i++) {
    final a = dots[i];
    for (int j = i + 1; j < dots.length; j++) {
      final b = dots[j], d = b - a;
      if (d.distance < 46) continue;
      final n = Offset(-d.dy, d.dx) / d.distance;
      var hits = 0, heavy = 0;
      for (int k = 1; k < 40; k++) {
        final v = a + d * (k / 40);
        if (dark(v) ||
            dark(v + n) ||
            dark(v - n) ||
            dark(v + n * 2) ||
            dark(v - n * 2)) {
          hits++;
        }
        // A pipe can cover eight pixels without reaching both ±4 probes,
        // especially if the detected dot lies off its centreline.
        if ((dark(v + n * 4) && dark(v - n * 4)) ||
            (dark(v + n * 3) && dark(v - n * 3)) ||
            (dark(v + n * 2) && dark(v - n * 4)) ||
            (dark(v - n * 2) && dark(v + n * 4))) {
          heavy++;
        }
        if (k - hits > 2 || heavy > 7) break;
      }
      final broken = hits < 37 || heavy > 7;
      _PrintGap? gap;
      if (broken) {
        // The printed number can be moved towards either end. Require
        // a real first arm, then trace both arms independently.
        if (gaps == null || hits < 6 || breaks.length >= 40) continue;
        gap = _numberGap(a, b, dark);
        if (gap == null) continue;
      } else if (heavy > 0 && hits < 39) {
        // Sparse samples can land on the digits themselves, making an
        // interrupted dimension look continuous. Confirm both stops before
        // interpreting a central dark spot as an intermediate joint.
        gap = _numberGap(a, b, dark);
        if (gap != null && (gaps == null || breaks.length >= 40)) continue;
      }
      // Two reversed filled arrowheads can resemble round dots. Their
      // ink extends well into the span but stops abruptly on the outside.
      bool taper(Offset p, Offset u) {
        bool broad(double depth) => dark(p + u * depth + n * 2) &&
            dark(p + u * depth - n * 2);
        return broad(6) && broad(7) && !broad(-4) && !broad(-5);
      }
      final axis = d / d.distance;
      if (taper(a, axis) && taper(b, -axis)) continue;
      // Do not mistake multiple touching spans for a single printed span.
      if (dots.any((p) {
        final t = ((p - a).dx * d.dx + (p - a).dy * d.dy) / d.distanceSquared;
        // A digit (especially 9) can produce a dot inside the gap.
        // Only ignore it inside the text crop, never along either arm.
        if (gap != null &&
            ((t - .5) * d.distance - gap.shift).abs() < gap.halfWidth) {
          return false;
        }
        return t > .02 && t < .98 && (a + d * t - p).distance < 4;
      })) {
        continue;
      }
      final line =
          (a: Offset(a.dx / w, a.dy / h), b: Offset(b.dx / w, b.dy / h));
      if (gap != null) {
        breaks[line] = gap;
        continue;
      }
      lines.add(line);
      if (lines.length > 180) return [];
    }
  }

  if (pipes != null) {
    for (final span in lines) {
      final pipe = _followExtensions(span, w, h, dark);
      if (pipe != null) pipes[span] = pipe;
    }
    _arrowDimensions(mask, w, h, dark, dots, lines, pipes,
        gaps == null ? null : breaks, compact, headerEnds == null ? null : drops, chainPipes);
    // At a tee the thick header can hide the first dimension dot.
    // The thin dimension and its other witness must still be visible.
    _findTeeLines(lines, pipes, w, h, dark, dots, outletStarts);
    offsets?.addAll(_offsetLines(
        lines.where((s) => !pipes.containsKey(s)).toList(), w, h, dark));
  }
  if (angleLabels != null && pipes != null) {
    // Check signs only beside lines linked to a pipe or a complete offset.
    for (final span in {
      ...pipes.keys,
      ...?offsets?.expand((path) => path.legs)
    }) {
      final a = Offset(span.a.dx * w, span.a.dy * h);
      final b = Offset(span.b.dx * w, span.b.dy * h);
      final length = (b - a).distance;
      final u = (b - a) / length;
      final n = Offset(-u.dy, u.dx);
      for (final side in [-1, 1]) {
        // Leave four pixels clear of the line, in the local print axes.
        final mid = (a + b) / 2 + n * (34 * side).toDouble();
        final center =
            _degreeCenter(mid, u, math.min(76.0, length * .31), dark);
        if (center == null) continue;
        angleLabels.add(Rect.fromCenter(
            center: Offset(center.dx / w, center.dy / h),
            width: 40 / w,
            height: 40 / h));
      }
    }
  }
  if (gaps != null) {
    for (final entry in breaks.entries) {
      final line = entry.key;
      final a = Offset(line.a.dx * w, line.a.dy * h);
      final b = Offset(line.b.dx * w, line.b.dy * h);
      final u = (b - a) / (b - a).distance;
      final gap = entry.value;
      final mid = (a + b) / 2 + u * gap.shift;
      if (_degreeCenter(mid, u, gap.halfWidth, dark,
              reach: compact.contains(line) ? 16 : 30) != null) {
        // Only suppress suggestions at this print. A real dimension with
        // the same digits on another leg remains available.
        final radius = math.min(22.0, gap.halfWidth * .55);
        angleLabels?.add(Rect.fromCenter(
            center: Offset(mid.dx / w, mid.dy / h),
            width: radius * 2 / w,
            height: radius * 2 / h));
        continue;
      }
      // A deliberately displaced gap does not measure perspective.
      // Both witnesses must still lead to one continuous parallel run.
      final displaced = gap.shift.abs() >= (b - a).distance * .06;
      final pipe = drops[line] ?? chainPipes[line] ?? _followExtensions(line, w, h, dark,
          shift: displaced ? null : gap.shift, allowStubs: compact.contains(line));
      if (pipe == null) continue;
      if (gap.blank) {
        // Keep blank labels out of the OCR crops and the AI evidence.
        blankSpans?[line] = pipe;
      } else if (_possiblyClippedNumber(
          _inlineGlyphs(mid, u, gap.halfWidth, dark))) {
        // Keep the extension lines for manual entry, but do not let an
        // otherwise readable fragment become an independent length.
        blankSpans?[line] = pipe;
        final rx = (u.dx.abs() * gap.halfWidth + u.dy.abs() * 12) / w;
        final ry = (u.dy.abs() * gap.halfWidth + u.dx.abs() * 12) / h;
        partialLabels?[line] = Rect.fromCenter(
            center: Offset(mid.dx / w, mid.dy / h),
            width: rx * 2,
            height: ry * 2).intersect(const Rect.fromLTWH(0, 0, 1, 1));
      } else {
        if (compact.contains(line)) {
          lines.removeWhere((old) =>
              !pipes!.containsKey(old) &&
              !offsets!.any((path) => path.legs.contains(old)) &&
              (_sameCompactStroke(old, line, w, h, 22) || (chainPipes.containsKey(line) && _overlapsChainLine(old, line, pipe, w, h)) ||
                  _sameCompactStroke(old, pipe, w, h, math.min(88, (b - a).distance * .1))));
        }
        if (drops.containsKey(line)) headerEnds?.add(line);
        gaps[line] = (halfWidth: gap.halfWidth, shift: gap.shift, pipe: pipe,
            compact: compact.contains(line));
      }
    }
    _terminalBends(gaps, w, h, dark, compact, dots, headerEnds ?? const {});
    _alignWitnessTips(gaps, w, h, dark, compact, headerEnds ?? const {});
  }
  return lines;
}

// Group connected columns along the print, independent of sheet rotation.
List<Rect> _printGlyphs(
    Offset mid, Offset u, double halfWidth, bool Function(Offset) dark,
    {int reach = 30}) {
  final n = Offset(-u.dy, u.dx);
  final glyphs = <Rect>[];
  Rect? glyph;
  for (int x = -halfWidth.floor() + 2; x < halfWidth - 1; x++) {
    final column = mid + u * x.toDouble();
    var top = 32, bottom = -32;
    for (int y = -reach; y <= reach; y++) {
      if (!dark(column + n * y.toDouble())) continue;
      top = math.min(y, top);
      bottom = y;
    }
    if (bottom < top) {
      if (glyph != null && glyph.width >= 2 && glyph.height >= 3) {
        glyphs.add(glyph);
      }
      glyph = null;
      continue;
    }
    final band = Rect.fromLTWH(
        x.toDouble(), top.toDouble(), 1, (bottom - top + 1).toDouble());
    glyph = glyph == null ? band : glyph.expandToInclude(band);
  }
  if (glyph != null && glyph.width >= 2 && glyph.height >= 3) glyphs.add(glyph);
  return glyphs;
}

// The edge of a crossing pipe can enter a corner of the text crop.
// Only the strokes intersecting the text baseline can be digits.
List<Rect> _inlineGlyphs(Offset mid, Offset u, double halfWidth,
        bool Function(Offset) dark) =>
    _printGlyphs(mid, u, halfWidth, dark)
        .where((r) => r.top <= 0 && r.bottom >= 0)
        .toList();

// Only for inline numbers between two independently found line arms.
// A blank digit at an end moves the remaining ink roughly half a digit
// off centre. An internal missing digit leaves an unusually wide space.
// Both are reasons to ask for a reading, never evidence of another value.
bool _possiblyClippedNumber(List<Rect> groups) {
  if (groups.isEmpty) return false;
  final ink = groups.reduce((a, b) => a.expandToInclude(b));
  final h = ink.height;
  if (h < 9 || h > 28 || ink.width < 1.15 * h ||
      ink.center.dy.abs() > h * .25 ||
      groups.any((g) => g.height < h * .72)) {
    return false;
  }
  // The ink bounds are integral columns, so their centre can move by
  // half a pixel. At small print sizes that can hide an entire lost digit.
  if (ink.center.dx.abs() + .5 >= h * .25) return true;
  for (int i = 1; i < groups.length; i++) {
    if (groups[i].left - groups[i - 1].right > h * .6) return true;
  }
  return false;
}

// A raised degree sign may be read as a full-height trailing zero. Work
// along the print, not the page axes. A reversed print has the small mark
// below the baseline at the opposite end. Never infer the actual angle.
Offset? _degreeCenter(
    Offset mid, Offset u, double halfWidth, bool Function(Offset) dark,
    {int reach = 30}) {
  final glyphs = _printGlyphs(mid, u, halfWidth, dark, reach: reach);
  if (glyphs.length < 2) return null;
  bool raised(Rect mark, Rect digits, double direction) {
    final h = digits.height;
    if (h < 10 ||
        mark.height > h * .62 ||
        mark.height < h * .16 ||
        mark.width > mark.height * 1.65 ||
        mark.width < mark.height * .5) {
      return false;
    }
    final rise = (digits.center.dy - mark.center.dy) * direction;
    final gap =
        direction > 0 ? mark.left - digits.right : digits.left - mark.right;
    return rise >= h * .19 && rise < h * .7 && gap <= h * .55;
  }

  if (!raised(glyphs.last, glyphs[glyphs.length - 2], 1) &&
      !raised(glyphs.first, glyphs[1], -1)) {
    return null;
  }
  final ink = glyphs.reduce((a, b) => a.expandToInclude(b));
  // Do not attribute a neighbouring annotation to this measurement.
  if (ink.center.dx.abs() > ink.height * .8 || ink.width > ink.height * 5) {
    return null;
  }
  return mid + u * ink.center.dx + Offset(-u.dy, u.dx) * ink.center.dy;
}

// A thin dimension can cross a thick neighbouring run on the way to
// its printed number. Verify the run continues on both sides of the
// crossing. An isolated blob or a weld dot must still stop the search.
bool _pipeCrossing(
  Offset center,
  Offset along,
  Offset normal,
  bool Function(Offset) dark,
) {
  for (int slope = -5; slope <= 5; slope++) {
    final across = normal + along * (slope / 4);
    var hits = 0;
    for (final k in [-18.0, -12.0, -7.0, 7.0, 12.0, 18.0]) {
      final p = center + across * k;
      if (dark(p) && dark(p + along * 2) && dark(p - along * 2)) hits++;
    }
    if (hits == 6) return true;
  }
  return false;
}

// Trace each dimension arm until it stops. An off-centre gap needs
// visible lettering between the stops as well as both witnesses.
_PrintGap? _numberGap(
  Offset a,
  Offset b,
  bool Function(Offset) dark, {
  bool arrow = false,
}) {
  final length = (b - a).distance;
  if (length < 126) return null;
  final u = (b - a) / length;
  final n = Offset(-u.dy, u.dx);
  double? arm(Offset start, Offset dir) {
    var missing = 0, heavy = 0, first = -1, last = -1;
    // Skip the ink of the already verified arrow wings.
    for (var k = arrow ? 27 : 8; k <= length * .72; k++) {
      final p = start + dir * k.toDouble();
      if (dark(p + n * 3) && dark(p - n * 3)) {
        if (first < 0) first = k;
        last = k;
        if (++heavy > 18) return null;
      }
      if (dark(p) ||
          dark(p + n) ||
          dark(p - n) ||
          dark(p + n * 2) ||
          dark(p - n * 2)) {
        missing = 0;
      } else if (++missing == 5) {
        final stop = k - 4;
        if (heavy > 4 &&
            (last - first + 1 > heavy + 2 ||
                first < 28 ||
                stop - last < 5 ||
                !_pipeCrossing(
                  start + dir * ((first + last) / 2),
                  dir,
                  n,
                  dark,
                ))) {
          return null;
        }
        return stop >= math.max(45, length * .15) ? length / 2 - stop : null;
      }
    }
    return null;
  }

  final left = arm(a, u);
  if (left == null) return null;
  final right = arm(b, -u);
  if (right == null) return null;
  // A tilted sheet moves the printed centre towards the shorter arm.
  // Measure the actual whitespace and validate its shift against the pipe.
  final shift = (right - left) / 2;
  final half = (left + right) / 2 - 1;
  final displaced = shift.abs() >= length * .06;
  if (displaced) {
    // The entire gap, including both stops, moves with the print.
    // Keep inside the unambiguous range of isoPrintedSpan and require
    // print-height ink. An off-centre blank, dash or pipe is insufficient.
    if (shift.abs() >= length * .22 || half < 15 || half > 109) return null;
  } else if (left < 15 || left > 110 || right < 15 || right > 110 ||
      math.max(left, right) > length * .19 ||
      shift.abs() > math.min(half * .4, length * .027)) {
    return null;
  }
  final mid = (a + b) / 2 + u * shift;
  if (displaced) {
    final groups = _inlineGlyphs(mid, u, half, dark);
    if (groups.isEmpty || groups.length > 6) return null;
    final ink = groups.reduce((a, b) => a.expandToInclude(b));
    if (ink.height < 8 || ink.height > 44 ||
        ink.center.dx.abs() > ink.height * .65 ||
        ink.center.dy.abs() > ink.height * .3 ||
        ink.width < ink.height || ink.width > 2 * half - 4) {
      return null;
    }
  }
  for (final side in [-1.0, 1.0]) {
    var ink = 0;
    for (var x = -half + 3; x < half - 2; x += 2) {
      final p = mid + u * x;
      if (dark(p + n * (side * 5)) || dark(p + n * (side * 8))) ink++;
    }
    if (ink >= 3) continue;
    // At small scales both +/-5 px probes can miss a clearly printed
    // number. Require several separated, centred glyphs of similar height
    // instead. A single speck, weld, dash or raised degree mark cannot
    // bridge the break. This still needs extensions, a pipe and real OCR.
    if (half > 42) return null;
    final glyphs = _printGlyphs(mid, u, half, dark);
    if (glyphs.isEmpty && half >= 22) {
      // Interrupted dimension with genuinely empty label space. Require
      // white paper on both sides of the baseline, never a partial glyph.
      for (int x = -half.floor() + 4; x < half - 3; x++) {
        for (int y = -12; y <= 12; y++) {
          if (dark(mid + u * x.toDouble() + n * y.toDouble())) return null;
        }
      }
      return (halfWidth: half, shift: shift, blank: true);
    }
    if (glyphs.isEmpty || glyphs.length > 6) return null;
    final text = glyphs.reduce((a, b) => a.expandToInclude(b));
    // A small number missing an outer digit may still have both line
    // arms. Retain its geometry for manual entry only. Do not relax the
    // requirements for a number that could actually be sent to OCR.
    final fragment = text.center.dx.abs() <= text.height * .65 &&
        _possiblyClippedNumber(glyphs);
    // Fonts with a low cap height may sit a few pixels above the axis.
    // Require multiple consistent strokes straddling the baseline.
    final baseline = glyphs.length >= 2 &&
            glyphs.every((g) => g.top < 0 && g.bottom > 0)
        ? math.max(2.0, text.height * .25)
        : 2.0;
    if (text.height < 8 || text.height > 15 ||
        text.center.dy.abs() > baseline || text.width > 2 * half - 5 ||
        (!fragment && (text.center.dx.abs() > 3 || text.width < half * .55)) ||
        glyphs.any((g) => g.height < text.height * .72 ||
            (g.center.dy - text.center.dy).abs() > 2)) {
      return null;
    }
    if (glyphs.length == 1) {
      // Tiny digits can touch after JPEG compression. A solid symbol
      // must not qualify: require repeated strokes across the centre.
      if (!fragment && text.width < text.height * 1.65) return null;
      var rows = 0;
      for (int y = -2; y <= 2; y++) {
        final start = mid + n * (text.center.dy + y);
        int strokes = 0;
        bool inside = false;
        for (int x = text.left.floor(); x < text.right; x++) {
          final hit = dark(start + u * x.toDouble());
          if (!inside && hit) strokes++;
          inside = hit;
        }
        if (strokes >= 3) rows++;
      }
      if (rows < 3) return null;
    }
    break;
  }
  return (halfWidth: half, shift: shift, blank: false);
}

// Work in pixels before normalizing, including on portrait photos. Follow
// both thin strokes to one broad, parallel stroke. A nearby label, a pipe
// crossing a leader, or a second equally plausible pipe is not a match.
IsoDotLine? _followExtensions(
    IsoDotLine span, int w, int h, bool Function(Offset) dark,
    {double? shift, bool allowStubs = false}) {
  Offset pixels(Offset p) => Offset(p.dx * w, p.dy * h);
  Offset unit(Offset p) => Offset(p.dx / w, p.dy / h);
  final a = pixels(span.a), b = pixels(span.b);
  final length = (b - a).distance;
  final along = (b - a) / length;
  final normal = Offset(-along.dy, along.dx);
  final limit = math.min(460, (math.min(w, h) * .44).round());
  final matches = <IsoDotLine>[];
  for (final sign in [-1.0, 1.0]) {
    final across = normal * sign;
    // Search for a broad stripe in the central portion of the span.
    bool broad(Offset p) =>
        dark(p) &&
        dark(p + across * 2) &&
        dark(p - across * 2) &&
        dark(p + across) &&
        dark(p - across);
    bool stripe(int distance) {
      final mid = (a + b) / 2 + across * distance.toDouble();
      var count = 0;
      for (final k in [0, -1, 1, -2, 2]) {
        if (broad(mid + along * (length * k * .087))) count++;
      }
      return count >= 4;
    }

    bool reaches(Offset p, Offset delta) {
      var hits = 0, wide = 0, firstWide = 24;
      for (var k = 0; k < 24; k++) {
        final v = p + delta * ((.085 + .83 * k / 23));
        if (dark(v) ||
            dark(v + along) ||
            dark(v - along) ||
            dark(v + along * 2) ||
            dark(v - along * 2)) {
          hits++;
        }
        if (dark(v + along * 4) && dark(v - along * 4)) {
          if (wide == 0) firstWide = k;
          wide++;
        }
      }
      if (hits < 21) return false;
      if (wide < 6) return true;
      // A flange face can overlap the last part of the witness. Require
      // a thin approach and a continuous crossbar beyond the pipe axis.
      if (firstWide < 15 || firstWide + wide != 24) return false;
      for (final distance in [9.0, 15.0, 21.0]) {
        final v = p + delta + across * distance;
        if (!dark(v) || !dark(v + along * 2) || !dark(v - along * 2)) {
          return false;
        }
      }
      return true;
    }

    bool supported(Offset left, Offset right) {
      if (!dark(left + along * 3) || !dark(right - along * 3)) return false;
      var hits = 0;
      for (int k = 1; k < 32; k++) {
        final p = left + (right - left) * (k / 32);
        if (broad(p) || broad(p + across) || broad(p - across)) hits++;
      }
      return hits >= 30;
    }

    // Sample the centre of the pipe at both sides of the label. The
    // apparent distance to the dimension line changes with perspective.
    // Require agreement over paired sections to exclude a crossing.
    double? drift(double depth) {
      final slopes = <double>[];
      double? section(double t) {
        final point = a + (b - a) * t + across * depth;
        bool ink(int index) => broad(point + across * index.toDouble());
        var mid = 0;
        for (var i = 1; i <= 8 && !ink(mid); i++) {
          mid = ink(-i) ? -i : i;
        }
        if (!ink(mid)) return null;
        var lo = mid, hi = mid;
        while (lo > -18 && ink(lo - 1)) {
          lo--;
        }
        while (hi < 18 && ink(hi + 1)) {
          hi++;
        }
        if (hi - lo < 1 || hi - lo > 24 || lo <= -18 || hi >= 18) return null;
        return (hi + lo) / 2;
      }

      for (int k = 0; k < 8; k++) {
        final t = .14 + .032 * k;
        final first = section(t), last = section(1 - t);
        if (first == null || last == null || (first + last).abs() > 3) continue;
        slopes.add((last - first) / (1 - 2 * t));
      }
      if (slopes.length < 5) return null;
      slopes.sort();
      final change = slopes[slopes.length ~/ 2];
      if (slopes.where((v) => (v - change).abs() <= 2).length < 5 ||
          change.abs() > math.min(depth * .13, length * .04)) {
        return null;
      }
      return change;
    }

    var stripes = 0;
    for (var i = 16; i <= limit; i++) {
      if (!stripe(i)) continue;
      if (++stripes > 8) return null;
      final start = i;
      while (i < limit && stripe(i + 1)) {
        i++;
      }
      if (i == start && allowStubs && (shift ?? 0).abs() <= 2.5) {
        // Only one centre pixel can survive on a compressed 5 px pipe.
        // Require two short leaders and check the whole stripe here.
        final delta = _stubProjection(a,b,across,i.toDouble(),dark);
        if (delta != null) {
          if (matches.isNotEmpty) return null;
          matches.add((a: unit(a + delta), b: unit(b + delta)));
        }
        continue;
      }
      if (i - start < 1 || i - start > 24) continue;
      final depth = (i + start) / 2;
      final step = math.max(1.0, depth / 100);
      final steps = (math.min(length * .29, depth * .80) / step).floor();
      final change = drift(depth);
      // A displaced centre is admissible only when the two projected
      // witness lengths explain the displacement in the same direction.
      if (shift != null &&
          shift.abs() > 2.5 &&
          (change == null ||
              change * shift >= 0 ||
              (change + 4 * depth * shift / length).abs() > 2.5)) {
        continue;
      }

      // On a flat page one common shift resolves a wide flange at
      // either end. Allow separate offsets only for measurable tilt.
      // Oblique raster edges can introduce a sub-two-pixel difference
      // between the two ends of an otherwise parallel stripe.
      final shortLeg = allowStubs && length >= 230 && length <= 320 &&
          shift != null && shift.abs() <= 2 && depth >= 32;
      final driftLimit = shortLeg ? 2.0 : allowStubs ? 1.5 : .75;
      if (change != null && change.abs() > driftLimit) {
        List<int> witnesses(Offset point, double distance) {
          return [
            for (int j = -steps; j <= steps; j++)
              if (reaches(point, across * distance + along * (j * step))) j
          ];
        }

        final da = depth - change * .5, db = depth + change * .5;
        final leftMarks = witnesses(a, da), rightMarks = witnesses(b, db);
        bool narrow(List<int> marks) =>
            marks.isNotEmpty && (marks.last - marks.first) * step <= 10;
        // A shared dot at an elbow can see two thin strokes: its own
        // witness and the next dimension. Anchor on the unambiguous end.
        // Never pick between two pairs or use a pipe without both witnesses.
        if (!narrow(leftMarks) && !narrow(rightMarks)) continue;
        final tolerance = depth * .145 + 1;
        Offset? resolve(List<int> marks, List<int> opposite, double distance) {
          final candidates = narrow(marks) ? marks : [
            for (final m in marks)
              if (opposite.any((k) => (m - k).abs() * step <= tolerance)) m
          ];
          if (!narrow(candidates)) return null;
          return across * distance +
              along * (candidates[candidates.length ~/ 2] * step);
        }

        final va = resolve(leftMarks, rightMarks, da);
        final vb = resolve(rightMarks, leftMarks, db);
        if (va == null || vb == null || (va - vb).distance > tolerance) continue;
        final left = a + va, right = b + vb;
        if (!supported(left, right)) continue;
        if (matches.isNotEmpty) return null;
        matches.add((a: unit(left), b: unit(right)));
        continue;
      }

      // Without a reliable slope estimate require a common displacement
      // for both witnesses, as on a flat sheet.
      final choices = <int>[];
      for (var j = -steps; j <= steps; j++) {
        final delta = across * depth + along * (step * j);
        if (reaches(a, delta) &&
            reaches(b, delta) &&
            supported(a + delta, b + delta)) {
          choices.add(j);
        }
      }
      if (choices.isEmpty) {
        // On a short leg both weld marks can cover the sections used
        // for the drift estimate. Require centred ink and use the full
        // two-witness, continuous-stripe check instead of inferring tilt.
        if (allowStubs && (change != null || shortLeg)) {
          final delta = _stubProjection(a, b, across, depth, dark);
          if (delta != null) {
            if (matches.isNotEmpty) return null;
            matches.add((a: unit(a + delta), b: unit(b + delta)));
          }
        }
        continue;
      }
      if ((choices.last - choices.first) * step > 10 || matches.isNotEmpty) {
        return null;
      }
      final offset = across * depth + along * (choices[choices.length ~/ 2] * step);
      matches.add((a: unit(a + offset), b: unit(b + offset)));
    }
  }
  return matches.singleOrNull;
}

/// Match in normalized drawing space. Do not select by distance alone.
/// The label must sit near the middle of exactly one candidate span.
IsoDotLine? isoPrintedSpan(List<IsoDotLine> lines, Offset label) {
  return lines.where((line) {
    final d = line.b - line.a;
    final t = ((label - line.a).dx * d.dx + (label - line.a).dy * d.dy) /
        d.distanceSquared;
    return t > .28 && t < .72 && (line.a + d * t - label).distance < .06;
  }).singleOrNull;
}

/// Keep every supported span and its actual pipe, including orientation
/// reversals. In particular a gap cannot replace a confirmed solid line.
bool prefersLargerIsoFrame(IsoInspection base, IsoInspection candidate) {
  if (base.offsets.isNotEmpty || base.angleLabels.isNotEmpty ||
      candidate.sheet.pipes.length + candidate.gaps.length <=
          base.sheet.pipes.length + base.gaps.length) {
    return false;
  }
  bool near(Offset a, Offset b) => (a - b).distance <= .008;
  bool matches(IsoDotLine a, IsoDotLine b) =>
      near(a.a, b.a) && near(a.b, b.b) || near(a.a, b.b) && near(a.b, b.a);
  bool retained(Map<IsoDotLine, IsoDotLine> old, Map<IsoDotLine, IsoDotLine> fresh) {
    final used = <IsoDotLine>{};
    for (final entry in old.entries) {
      final hit = fresh.entries.where((e) => matches(entry.key, e.key) &&
          matches(entry.value, e.value)).singleOrNull;
      if (hit == null || !used.add(hit.key)) return false;
    }
    return true;
  }
  return retained(base.sheet.pipes, candidate.sheet.pipes) &&
      retained(base.gaps.map((k,v) => MapEntry(k, v.pipe)),
          candidate.gaps.map((k,v) => MapEntry(k, v.pipe)));
}
