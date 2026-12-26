import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'iso_dimension_dots.dart';

/// Rectify labels next to the middle of a measured span. Both directions
/// are needed because the page may have been photographed on its side.
class IsoLabelStrip {
  IsoLabelStrip(this.mid, this.unit, this.bounds, this.origin,
      {required this.line, this.gap, this.retry, this.compact = false, this.zoom = 1});
  final IsoDotLine line;
  final IsoDotLine? retry;
  final IsoDotLine? gap;
  final Offset mid, unit, origin;
  final Rect bounds;
  final double zoom;
  final bool compact;

  Offset restore(Offset point) {
    final v = (point - origin) / zoom;
    return mid + unit * v.dx + Offset(-unit.dy, unit.dx) * v.dy;
  }

  // Some readers pad the text rectangle as far as the dimension stroke.
  // Only trim padding when the photo itself shows uninterrupted paper
  // between that stroke and the ink. Never relax the prefix / suffix edges.
  Rect? restorePaddedBox(Rect box, ByteData rgba, int width, int height) {
    if (gap != null ||
        box.isEmpty ||
        !box.isFinite ||
        box.height < 16 ||
        box.left < bounds.left + 2 ||
        box.right >= bounds.right - 2) {
      return null;
    }
    final below = origin.dy < bounds.top;
    final edge = below ? box.top - origin.dy : origin.dy - box.bottom;
    if (edge < 0 || edge > 2 || rgba.lengthInBytes < width * height * 4) {
      return null;
    }
    final sign = below ? 1 : -1;
    int brightness(int x, int distance) {
      final pt = restore(Offset(x.toDouble(), origin.dy + sign * distance));
      final px = pt.dx.floor(), py = pt.dy.floor();
      if (px < 0 || py < 0 || px >= width || py >= height) return -1;
      final i = (py * width + px) * 4;
      if (rgba.getUint8(i + 3) < 250) return -1;
      return (rgba.getUint8(i) + rgba.getUint8(i + 1) + rgba.getUint8(i + 2)) ~/
          3;
    }

    var ink = 0;
    for (var x = box.left.floor(); x <= box.right.ceil(); x++) {
      for (var d = 3; d <= 6; d++) {
        if (brightness(x, d) < 190) return null;
      }
      for (var d = 7; d <= 15; d++) {
        final light = brightness(x, d);
        if (light < 0) return null;
        if (light < 130) {
          ink++;
          break;
        }
      }
    }
    if (ink < box.width * .15) return null;
    return restoreBox(Rect.fromLTRB(box.left, below ? origin.dy + 4 : box.top,
        box.right, below ? box.bottom : origin.dy - 4));
  }

  Rect? restoreBox(Rect box) {
    // An edge may truncate a digit or hide a diameter prefix.
    if (gap != null && !box.contains(origin)) return null;
    // Keep the full safety margin on the sides (a clipped prefix or
    // digit changes the number). The edge towards a known dimension
    // line now includes two more rows, with a 1 px clear margin.
    final safe = bounds.deflate(2 * zoom);
    if (compact &&
        (box.left > bounds.left + 10 * zoom ||
            box.right < bounds.right - 10 * zoom)) {
      return null;
    }
    final high = gap == null && origin.dy < bounds.top;
    final low = gap == null && origin.dy > bounds.bottom;
    if (box.isEmpty ||
        box.left < safe.left ||
        box.right >= safe.right ||
        box.top < safe.top - (high ? 1 : 0) ||
        box.bottom >= safe.bottom + (low ? 1 : 0) ||
        (box.center.dx - origin.dx).abs() > bounds.width * .2) {
      return null;
    }
    return Rect.fromPoints(restore(box.topLeft), restore(box.bottomRight))
        .expandToInclude(
            Rect.fromPoints(restore(box.bottomLeft), restore(box.topRight)));
  }
}

class IsoLabelAtlas {
  IsoLabelAtlas._(this.strips, this.width, this.height);
  final List<IsoLabelStrip> strips;
  final int width, height;

  static IsoLabelAtlas? layout(List<IsoDotLine> lines, int w, int h,
      {Map<IsoDotLine, IsoGap> gaps = const {},
      bool below = false,
      Set<IsoDotLine> retryAbove = const {},
      Set<IsoDotLine> retryBelow = const {},
      Set<IsoDotLine> retryGaps = const {},
      Set<IsoDotLine> checkPrefix = const {},
      Set<IsoDotLine> resampled = const {}}) {
    final strips = <IsoLabelStrip>[];
    const cellW = 300, cellH = 108;
    // Append extra strips only after every normal label. Never evict
    // an original crop, increase the image limit or add another OCR call.
    final retry = below
        ? lines
            .where(
                (line) => retryAbove.contains(line) && !gaps.containsKey(line))
            .toSet()
        : const <IsoDotLine>{};
    final count = lines.length + retry.length;
    final columns = count <= 8
        ? 1
        : count <= 16
            ? 2
            : 4;
    Offset pixel(Offset p) => Offset(p.dx * w, p.dy * h);
    final passes = [...lines, ...retry];
    // Compact centred labels can fail at native resolution. Reuse empty
    // space at the end of the second pass without changing earlier crops.
    if (below) {
      passes.addAll(lines
          .where((line) =>
              retryGaps.contains(line) &&
              (gaps[line]?.halfWidth ?? double.infinity) <= 42)
          .toSet());
    }
    // At an elbow the baseline can fuse with digits *below* the line.
    // Append a clean inset after the existing retries without moving them.
    final insetStart = passes.length;
    if (below) passes.addAll(retry.where(retryBelow.contains));
    // Append only after the normal retries, with unchanged cell positions.
    final verifyStart = passes.length;
    if (below) {
      passes.addAll(lines.where((l) => checkPrefix.contains(l) &&
          !gaps.containsKey(l) && !retry.contains(l)).toSet());
    }
    for (final (index, l) in passes.indexed) {
      final extra = index >= lines.length;
      final verify = index >= verifyStart;
      final inset = index >= insetStart && !verify;
      final underneath = below && (!extra || inset);
      final a = pixel(l.a), b = pixel(l.b);
      final d = b - a;
      if (!d.isFinite || d.distance < 70) continue;
      final gap = gaps[l];
      if (below && gap != null && !extra) continue;
      // A vertical dimension is resampled when turned upright. For a
      // compact retry, enlarge it slightly more in the same OCR sheet.
      final vertical = d.dy.abs() > d.dx.abs() * 2;
      // Tiny inline numbers can lose the top loop of a digit when we
      // turn the shaft upright at native size. Sample the source directly
      // into a larger cell before OCR; keep the independent retry at 2x.
      final tiny = gap != null && gap.compact && gap.halfWidth <= 17.5 &&
          resampled.contains(l);
      final zoom = extra && gap != null
          ? (vertical ? 2.25 : 2.0)
          : tiny || verify ? 1.65 : 1.0;
      final half = gap != null
          ? (gap.halfWidth + (gap.compact ? 3 : 0)) * zoom
          : math.min(108.0, d.distance * .45);
      for (final u in [d / d.distance, -d / d.distance]) {
        final i = strips.length;
        final base = Offset(
            (i % columns + .5) * cellW, (i ~/ columns + 1) * cellH - 9.0);
        final bounds = Rect.fromLTRB(
            base.dx - half,
            base.dy - (inset ? 67 : underneath ? 70 : 68),
            base.dx + half,
            base.dy - (below || gap != null ? 3 : 1));
        strips.add(IsoLabelStrip(
            (a + b) / 2 + (d / d.distance) * (gap?.shift ?? 0),
            u,
            bounds,
            gap != null
                ? bounds.center
                : underneath
                    ? base - const Offset(0, 71)
                    : base,
            line: l,
            zoom: zoom,
            compact: gap?.compact ?? false,
            retry: extra ? l : null,
            gap: gap == null ? null : l));
      }
      if (strips.length >= 60) break;
    }
    if (strips.isEmpty) return null;
    return IsoLabelAtlas._(strips, columns * cellW,
        ((strips.length + columns - 1) ~/ columns) * cellH);
  }

  Future<Uint8List?> raster(ui.Image image,
      {Set<IsoDotLine> resampled = const {}}) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..drawColor(Colors.white, BlendMode.src);
    final paint = Paint()..filterQuality = FilterQuality.medium;
    for (final strip in strips) {
      canvas.save();
      var crop = strip.bounds;
      if (strip.compact) {
        // Preserve the complete digit strokes. Exclude only the thin
        // shaft entering the crop along its baseline, leaving white
        // padding for OCR and keeping the original image untouched.
        crop = Rect.fromLTRB(crop.left + 3 * strip.zoom, crop.top,
            crop.right - 3 * strip.zoom, crop.bottom);
        // Resampled windows already have an enlarged margin on each side.
        final preserveEdge = strip.retry != null && !resampled.contains(strip.line);
        for (final edge in [crop.left, crop.right]) {
          canvas.clipRect(Rect.fromCenter(
              center: Offset(edge, crop.center.dy),
              // The shaft may touch the final zero. Leave a small
              // extra margin for its outer stroke on the enlarged retry.
              width: (preserveEdge ? 5 : 8) * strip.zoom,
              height: 5 * strip.zoom),
              clipOp: ui.ClipOp.difference);
        }
      }
      canvas
        ..clipRect(crop)
        ..translate(strip.origin.dx, strip.origin.dy)
        ..scale(strip.zoom)
        ..rotate(-strip.unit.direction)
        ..drawImage(image, -strip.mid, paint)
        ..restore();
    }
    final picture = recorder.endRecording();
    try {
      final bitmap = await picture.toImage(width, height);
      try {
        final data = await bitmap.toByteData(format: ui.ImageByteFormat.png);
        return data?.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      } finally {
        bitmap.dispose();
      }
    } finally {
      picture.dispose();
    }
  }
}

/// Locate the full height of the digits on a 2x source crop. Ignore the
/// narrow shaft only for measuring the centre. Never cut into a glyph.
IsoGap? refineIsoPrintGap(IsoGap gap, ByteData rgba, int width, int height) {
  if (!gap.compact || width < 60 || width > 200 || height < 24 ||
      height > 120 || rgba.lengthInBytes != width * height * 4) {
    return null;
  }
  var first = width, last = -1;
  for (var x = 0; x < width; x++) {
    for (var y = 0; y < height; y++) {
      if ((y + .5 - height / 2).abs() < 5) continue;
      final i = (y * width + x) * 4;
      if (rgba.getUint8(i + 3) < 250) return null;
      if (rgba.getUint8(i) + rgba.getUint8(i + 1) + rgba.getUint8(i + 2) >= 510) continue;
      if (y < 3 || y >= height - 3) return null;
      first = math.min(first, x);
      last = x;
    }
  }
  final shift = (first + last + 1 - width) / 4;
  final half = (last - first + 1) / 4 + 4;
  if (first < 14 || last >= width - 14 || shift.abs() > 4 ||
      shift.abs() < .5 || half < 15 || (half - gap.halfWidth).abs() > 4) {
    return null;
  }
  return (halfWidth: half, shift: gap.shift + shift, pipe: gap.pipe, compact: true);
}
