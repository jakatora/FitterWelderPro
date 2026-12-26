part of 'iso_dimension_locations.dart';

/// Inspect an unresolved junction at source resolution. Only for explicit
/// on-device review, never a new segment or proof of a fitting.
Future<Uint8List?> isoJunctionCrop(Uint8List bytes, Rect region) async {
  if (!region.isFinite || region.shortestSide < 12) return null;
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final desc = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (desc.width * desc.height > 64000000) return null;
      final ratio =
          math.min(1.0, math.sqrt(28000000 / (desc.width * desc.height)));
      final codec = await desc.instantiateCodec(
          targetWidth: (desc.width * ratio).round(),
          targetHeight: (desc.height * ratio).round());
      try {
        final image = (await codec.getNextFrame()).image;
        try {
          final src = Rect.fromLTRB(
              region.left / desc.width * image.width,
              region.top / desc.height * image.height,
              region.right / desc.width * image.width,
              region.bottom / desc.height * image.height);
          if (src.left < 0 ||
              src.top < 0 ||
              src.right > image.width ||
              src.bottom > image.height) {
            return null;
          }
          final scale = math.min(4.0, 960 / src.longestSide);
          final width = (src.width * scale).round(),
              height = (src.height * scale).round();
          final recorder = ui.PictureRecorder();
          Canvas(recorder).drawImageRect(
              image,
              src,
              Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
              Paint()..filterQuality = FilterQuality.medium);
          final pic = recorder.endRecording();
          try {
            final tile = await pic.toImage(width, height);
            try {
              final png = await tile.toByteData(format: ui.ImageByteFormat.png);
              return png?.buffer
                  .asUint8List(png.offsetInBytes, png.lengthInBytes);
            } finally {
              tile.dispose();
            }
          } finally {
            pic.dispose();
          }
        } finally {
          image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } finally {
      desc.dispose();
    }
  } catch (_) {
    return null;
  } finally {
    buffer.dispose();
  }
}

/// A label beside a short extension may be on a leader. Keep only a
/// single plain OCR candidate and require the fitter to check the arrows.
typedef IsoNearbyNumber = ({double number, Rect box});

Future<IsoNearbyNumber?> isoJunctionCandidate(Uint8List crop) async {
  try {
    final raw = await localWords(crop, uprightOnly: true, bundledOnly: true);
    if (raw == null || raw['notes'] is! List) return null;
    // IHDR dimensions of our own PNG raster.
    final header = ByteData.sublistView(crop);
    final w = header.getUint32(16), h = header.getUint32(20);
    final values = <IsoNearbyNumber>[];
    for (final note in (raw['notes'] as List).whereType<Map>()) {
      if (note['upright'] == false || note['text'] is! String) continue;
      final text = (note['text'] as String).trim();
      if (!RegExp(r'^[1-9]\d{1,4}$').hasMatch(text)) continue;
      final number = plainIsoNumber(text);
      final xy = note['box'];
      if (number == null || xy is! List || xy.length != 4) continue;
      final r = Rect.fromLTRB(xy[0] / w, xy[1] / h, xy[2] / w, xy[3] / h);
      if (!r.isFinite ||
          r.isEmpty ||
          r.left < .04 ||
          r.top < .04 ||
          r.right > .96 ||
          r.bottom > .96 ||
          (r.center - const Offset(.5, .5)).distance > .35) {
        continue;
      }
      values.add((number: number, box: r));
    }
    return values.singleOrNull;
  } catch (_) {
    return null;
  }
}

// A detailed pass never rescales the stored photo or changes its hash.
// Read a bounded number of windows sequentially and batch only verified
// inline labels into the existing upright OCR atlas.
Future<({IsoSheetLines sheet, Map raw})> _readIsoDetails(
    ui.ImageDescriptor desc,
    ui.Image overview,
    IsoSheetLines sheet,
    Map raw,
    List<Rect> suppressed,
    List<IsoOffsetPath> offsets,
    Map<IsoDotLine, IsoDotLine> blanks,
    Map<IsoDotLine, Uint8List> sourcePrints,
    Set<IsoDotLine> headerEnds, {
    double deskewAngleDeg = 0,
    IsoPhotoNormalization? photoNorm,
}) async {
  final original = (sheet: sheet, raw: raw);
  final w = overview.width, h = overview.height;
  final long = math.max(desc.width, desc.height);
  if (long < 2400 ||
      desc.width * desc.height > 64000000 ||
      sheet.pipes.length >= 30) {
    return original;
  }
  final scale = math.min(1.0,
      math.min(6400 / long, math.sqrt(28000000 / (desc.width * desc.height))));
  final tw = (desc.width * scale).floor(), th = (desc.height * scale).floor();
  if (tw < w || th < h) return original;
  try {
    // When the sheet was photographed sideways or upside down, align the
    // overview and detail tiles upright using the dominant OCR orientation so
    // stroke-order window ranking and valve-chain tracing match 0-deg quality.
    final turns = _dominantDetailTurns(raw);
    final swapAxes = turns == 1 || turns == 3;
    final ow = swapAxes ? h : w, oh = swapAxes ? w : h;
    final deskewMeta = deskewAngleDeg != 0
        ? IsoDeskewTransform(origW: tw, origH: th, angleDeg: deskewAngleDeg)
        : null;
    final effTw = deskewMeta?.deskewW ?? tw;
    final effTh = deskewMeta?.deskewH ?? th;
    final uw = swapAxes ? effTh : effTw, uh = swapAxes ? effTw : effTh;
    ui.Image? turnedOverview;
    final ByteData? data;
    try {
      if (turns != 0) {
        turnedOverview = await _rotateUiImage(overview, turns);
        data = await turnedOverview.toByteData(format: ui.ImageByteFormat.rawRgba);
      } else {
        data = await overview.toByteData(format: ui.ImageByteFormat.rawRgba);
      }
    } finally {
      turnedOverview?.dispose();
    }
    if (data == null) return original;
    // At higher resolutions each window covers a smaller fraction of
    // the sheet. Include the short returns after long headers and tables.
    final dense = math.max(tw, th) >= 5400;
    final windows = deskewMeta != null || dense
        ? await compute(
            (frame) => isoDetailWindowsWithBudget(
              frame,
              maxWindows: deskewMeta != null ? 14 : 12,
              maxPixels: deskewMeta != null ? 20000000 : 15000000,
            ),
            (
              width: ow,
              height: oh,
              targetWidth: uw,
              targetHeight: uh,
              rgba: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            ),
          )
        : await compute(isoDetailWindows, (
            width: ow,
            height: oh,
            targetWidth: uw,
            targetHeight: uh,
            rgba: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          ));
    if (windows.isEmpty) return original;
    final codec =
        await desc.instantiateCodec(targetWidth: tw, targetHeight: th);
    final ui.Image decodedImage;
    try {
      decodedImage = (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
    final ui.Image rawImage;
    if (photoNorm != null) {
      try {
        rawImage = await _normalizeUiImage(decodedImage, photoNorm);
      } finally {
        decodedImage.dispose();
      }
    } else {
      rawImage = decodedImage;
    }
    ui.Image? deskewedFull;
    try {
      if (rawImage.width != tw || rawImage.height != th) return original;
      final gaps = <IsoDotLine, IsoGap>{};
      final resampled = <IsoDotLine>{};
      final existing = [
        ...sheet.pipes.values,
        ...blanks.values,
        for (final path in offsets) path.pipe,
      ];
      // A single tile can contain a long readable line and several much
      // smaller runs. One hit must not suppress a second look at their tips.
      final maxSide = math.max(tw, th);
      final multiscale = maxSide >= 3600 &&
          (maxSide < 6000 || scale < 1) && deskewMeta == null;
      // Allow one more small tile on pages whose strokes require the
      // highest magnification. The per-tile limit still applies.
      var retryPixels = deskewMeta != null || multiscale ? 24000000 : 12000000;
      if (multiscale && maxSide < 5500) retryPixels += 2000000;
      var junctionBudget = 4194304;
      Offset upright(Offset p) {
        final q = _unrotateNorm(p, (4 - turns) % 4);
        return Offset(q.dx * uw, q.dy * uh);
      }

      // Search only after the normal pass, when both bordering runs
      // have been independently located. Keep all original geometry
      // checks and require the detected pipe to reach both loose ends.
      Iterable<(Rect, IsoDotLine?)> regions() sync* {
        for (final area in windows) {
          yield (area, null);
        }
        final pairs = isoReturnSearchPairs([
          for (final g in gaps.values)
            (a: upright(g.pipe.a), b: upright(g.pipe.b)),
        ]);
        for (final pair in pairs) {
          final c = (pair.a + pair.b) / 2;
          // Keep the crop on the same two-pixel grid as the source.
          final area = Rect.fromCenter(
            center: Offset(2.0 * (c.dx / 2).floor(), 2.0 * (c.dy / 2).floor()),
            width: 600, height: 600,
          );
          if (area.left >= 0 && area.top >= 0 && area.right <= uw && area.bottom <= uh) {
            yield (area, pair);
          }
        }
      }

      var returnBudget = 4194304;
      for (final (r, pair) in regions()) {
        final before = gaps.length;
        final beforeHeaders = headerEnds.length;
        // A compact print may need another sampling scale for its
        // arrowheads. Re-read geometry only and keep the original ink.
        // At intermediate resolutions a fixed multiplier can leave
        // small solid arrowheads below the minimum shaft width. Target
        // the same effective sampling density without enlarging the page.
        final second = maxSide < 5500
            ? math.min(1.6, 6800 / maxSide)
            : r.longestSide > 2048 && r.shortestSide <= 720
                ? 1.2
                : 1.08;
        // A long diagonal may fit at 125% but exceed the allocation at
        // the preferred scale. Keep one bounded retry in either case.
        final preferred = deskewMeta != null && second < 1.18 ? 1.18 : second;
        final retry =
            preferred > 1.25 && r.width * r.height * preferred * preferred > 4194304
                ? 1.25
                : preferred;
        // Large sources already scaled down to the decoder's pixel cap
        // benefit from a second magnification of the arrowheads.
        final alternate =
            math.min(1.6, (maxSide >= 6000 ? 7600 : 6200) / maxSide);
        final high = math.min(1.65, 7200 / maxSide);
        final junction = pair == null && multiscale && high > retry + .02 &&
            junctionBudget > 0;
        final ratios = pair == null
            ? [1.0, retry,
                if (multiscale && (alternate - retry).abs() > .02) alternate,
                if (junction) high]
            : <double>{1.0, (6200 / maxSide).clamp(1.0, 1.6).toDouble(),
                (6800 / maxSide).clamp(1.0, 1.6).toDouble()};
        for (final ratio in ratios) {
          if (pair != null && gaps.length > before) break;
          final width = (r.width * ratio).round(),
              height = (r.height * ratio).round();
          // A dense cluster may contain a short leg ending at a tee.
          // Revisit one such cluster without taking the normal retry
          // budget away from the pipes further along the route.
          if (pair != null) {
            if (width * height > returnBudget) break;
            returnBudget -= width * height;
          } else if (junction && ratio == high) {
            if (gaps.length - before < 2 || headerEnds.length != beforeHeaders ||
                width * height > junctionBudget) {
              continue;
            }
            junctionBudget = 0;
          } else if (ratio > 1) {
            if (width * height > 4194304 || width * height > retryPixels) {
              continue;
            }
            retryPixels -= width * height;
          }
          final recorder = ui.PictureRecorder();
          _drawRotatedWindow(Canvas(recorder), rawImage, r, ratio, turns,
              deskew: deskewMeta);
          final pic = recorder.endRecording();
          final ui.Image tile;
          try {
            tile = await pic.toImage(width, height);
          } finally {
            pic.dispose();
          }
          final _ImageEvidence evidence;
          try {
            evidence = await _detectDots(tile);
          } finally {
            tile.dispose();
          }
          final local = evidence.$1;
          Offset page(Offset p) => _unrotateNorm(
              Offset((r.left + p.dx * width / ratio) / uw,
                  (r.top + p.dy * height / ratio) / uh),
              turns);
          IsoDotLine restore(IsoDotLine l) => (a: page(l.a), b: page(l.b));
          final inside = Rect.fromLTWH(0, 0, r.width, r.height).deflate(12);
          bool interior(Offset p) =>
              inside.contains(Offset(p.dx * r.width, p.dy * r.height));
          for (final entry in local.gaps.entries) {
            final line = entry.key, g = entry.value;
            if (![line.a, line.b, g.pipe.a, g.pipe.b].every(interior) ||
                isoPrintedSpan([...local.sheet.lines, ...local.gaps.keys],
                        (line.a + line.b) / 2) !=
                    line ||
                local.sheet.pipes.values.any((p) => _coversRun(g.pipe, p))) {
              continue;
            }
            final span = restore(line), pipe = restore(g.pipe);
            if (pair != null) {
              final a = upright(pipe.a), b = upright(pipe.b);
              bool fits(Offset x, Offset y) =>
                  (x - pair.a).distance <= 12 && (y - pair.b).distance <= 12;
              if (!fits(a, b) && !fits(b, a)) continue;
            }
            bool same(IsoDotLine p, IsoDotLine q) {
              bool near(Offset a, Offset b) => (a - b).distance < .004;
              return near(p.a, q.a) && near(p.b, q.b) ||
                  near(p.a, q.b) && near(p.b, q.a);
            }

            // Never replace a visible run, its projection or a blank
            // awaiting manual confirmation with a different scale.
            if (existing.any((p) =>
                    same(pipe, p) ||
                    _coversRun(pipe, p) ||
                    _coversRun(p, pipe)) ||
                gaps.keys.any((s) => same(span, s)) ||
                gaps.values.any((other) => same(pipe, other.pipe)) ||
                [
                  ...sheet.pipes.keys,
                  ...blanks.keys,
                  for (final path in offsets) ...path.legs
                ].any((s) =>
                    isoPrintedSpan([span], (s.a + s.b) / 2) != null ||
                    isoPrintedSpan([s], (span.a + span.b) / 2) != null) ||
                [...sheet.lines, ...blanks.keys].any((s) => same(span, s))) {
              continue;
            }
            // The four-pixel margin protects the first and last digit
            // when clipping the shaft. Scale only the printed ink.
            final margin = g.compact ? 4.0 : 0.0;
            if (ratio > 1) resampled.add(span);
            if (evidence.$5.contains(line)) headerEnds.add(span);
            gaps[span] = (
              pipe: pipe,
              halfWidth: (g.halfWidth - margin) / ratio +
                  margin +
                  (g.compact && ratio > 1 ? .75 : 0),
              shift: g.shift / ratio,
              compact: g.compact
            );
            if (gaps.length >= 24) break;
          }
          if (!multiscale && deskewMeta == null &&
              (local.gaps.isNotEmpty ||
                  local.sheet.pipes.isNotEmpty ||
                  evidence.$3.isNotEmpty ||
                  evidence.$4.isNotEmpty ||
                  local.angleLabels.isNotEmpty ||
                  local.offsets.isNotEmpty)) {
            break;
          }
        }
        if (gaps.length >= 24) break;
      }
      if (gaps.isEmpty) return original;
      final ui.Image image;
      if (deskewMeta != null) {
        deskewedFull = await _deskewUiImage(rawImage, deskewAngleDeg);
        image = deskewedFull;
      } else {
        image = rawImage;
      }
      final inspection = (
        sheet: (lines: <IsoDotLine>[], pipes: <IsoDotLine, IsoDotLine>{}),
        offsets: <IsoOffsetPath>[],
        angleLabels: suppressed,
        gaps: gaps
      );
      final confirmed = <IsoDotLine>{};
      final directions = <IsoDotLine, Set<bool>>{};
      final rotated = <({IsoDotLine span, Rect box, double mm})>[];
      final notes = await _readStrips(
          image, inspection, confirmed, rotated, {}, directions,
          resampled: resampled);
      if (notes == null) return original;
      if (confirmed.length < gaps.length) {
        final retry = await _readStrips(
            image, inspection, confirmed, rotated, {}, directions,
            below: true, resampled: resampled);
        if (retry != null) notes.addAll(retry);
      }
      // A sloping leader can extend the ink gap on just one side.
      // Re-centre only failed, compact reads using the original pixels.
      // Keep every other line in the collision check and leave the
      // full source crop intact for manual verification.
      if (confirmed.length < gaps.length) {
        final shifted = Map<IsoDotLine, IsoGap>.of(gaps);
        var changed = false;
        for (final span in gaps.keys.where((s) => !confirmed.contains(s)).take(6)) {
          final g = gaps[span]!;
          if (!g.compact || g.halfWidth < 16 || g.halfWidth > 42) continue;
          ui.Image? tile;
          try {
            tile = await _printTile(image, span, g, true);
            final rgba = await tile.toByteData(format: ui.ImageByteFormat.rawRgba);
            if (rgba == null) continue;
            final next = refineIsoPrintGap(g, rgba, tile.width, tile.height);
            if (next != null) {
              shifted[span] = next;
              changed = true;
            }
          } catch (_) {
            // An optional crop must not discard other verified numbers.
          } finally {
            tile?.dispose();
          }
        }
        if (changed) {
          final centered = await _readStrips(image, (
            sheet: inspection.sheet,
            offsets: inspection.offsets,
            angleLabels: inspection.angleLabels,
            gaps: shifted,
          ), confirmed, rotated, {}, directions,
              below: true, resampled: resampled);
          if (centered != null) notes.addAll(centered);
        }
      }
      if (confirmed.isEmpty) return original;
      for (final span in confirmed) {
        final bytes = await _sourcePrint(
            image, span, gaps[span]!, directions[span]?.singleOrNull);
        if (bytes != null) sourcePrints[span] = bytes;
      }
      final projected = <Map>[];
      for (final note in notes) {
        final box = (note['box'] as List).cast<double>();
        projected.add({
          ...note,
          'box': [
            box[0] * w / tw,
            box[1] * h / th,
            box[2] * w / tw,
            box[3] * h / th
          ]
        });
      }
      return (
        raw: {
          'orientations': [
            ...(raw['orientations'] as List),
            {'turns': 0, 'notes': projected}
          ]
        },
        sheet: (
          lines: [
            ...sheet.lines.where((l) =>
                sheet.pipes.containsKey(l) ||
                offsets.any((o) => o.legs.contains(l)) ||
                !confirmed.any((span) => _onConfirmedPipe(l, gaps[span]!.pipe))),
            ...confirmed
          ],
          pipes: {
            ...sheet.pipes,
            for (final span in confirmed) span: gaps[span]!.pipe
          }
        )
      );
    } finally {
      deskewedFull?.dispose();
      rawImage.dispose();
    }
  } catch (_) {
    // Retain the successful overview if the platform cannot decode a detail.
    return original;
  }
}

// Preserve a small, unmodified view of the ink for the fitter. The
// preview image is capped at 2048 px and may have lost these digits.
Future<Uint8List?> _sourcePrint(
    ui.Image image, IsoDotLine span, IsoGap gap, bool? forward) async {
  final bitmap = await _printTile(image, span, gap, forward);
  try {
    final data = await bitmap.toByteData(format: ui.ImageByteFormat.png);
    return data?.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    bitmap.dispose();
  }
}

Future<ui.Image> _printTile(
    ui.Image image, IsoDotLine span, IsoGap gap, bool? forward) async {
  Offset px(Offset p) => Offset(p.dx * image.width, p.dy * image.height);
  final a = px(span.a), b = px(span.b);
  final u = (b - a) / (b - a).distance;
  final center = (a + b) / 2 + u * gap.shift;
  final right = forward ?? (u.dx.abs() > u.dy.abs() ? u.dx >= 0 : u.dy <= 0);
  final width = (gap.halfWidth * 2 + 14).ceil();
  final height = (width * .45).ceil();
  final recorder = ui.PictureRecorder();
  Canvas(recorder)
    ..scale(2)
    ..translate(width / 2, height / 2)
    ..rotate(-(right ? u : -u).direction)
    ..drawImage(image, -center, Paint()..filterQuality = FilterQuality.medium);
  final pic = recorder.endRecording();
  try {
    return await pic.toImage(width * 2, height * 2);
  } finally {
    pic.dispose();
  }
}

bool _onConfirmedPipe(IsoDotLine line, IsoDotLine pipe) {
  final d = pipe.b - pipe.a;
  final len = d.distance;
  if (len < .005) return false;
  final u = d / len, n = Offset(-u.dy, u.dx);
  final od = line.b - line.a;
  final olen = od.distance;
  if (olen < .005) return false;
  final ou = od / olen;
  if ((u.dx * ou.dx + u.dy * ou.dy).abs() < .985) return false;
  final da = ((line.a - pipe.a).dx * n.dx + (line.a - pipe.a).dy * n.dy).abs();
  final db = ((line.b - pipe.a).dx * n.dx + (line.b - pipe.a).dy * n.dy).abs();
  if (da > .005 || db > .005) return false;
  final ta = (line.a - pipe.a).dx * u.dx + (line.a - pipe.a).dy * u.dy;
  final tb = (line.b - pipe.a).dx * u.dx + (line.b - pipe.a).dy * u.dy;
  final lo = math.min(ta, tb), hi = math.max(ta, tb);
  return hi > -.005 && lo < len + .005;
}

int _dominantDetailTurns(Map raw) {
  final orientations = raw['orientations'];
  if (orientations is! List) return 0;
  final counts = <int, int>{0: 0, 1: 0, 2: 0, 3: 0};
  final seen = <int>{};
  for (final pass in orientations.whereType<Map>()) {
    final t = pass['turns'];
    final notes = pass['notes'];
    if (t is! int || t < 0 || t > 3 || notes is! List || !seen.add(t)) continue;
    counts[t] = (counts[t] ?? 0) +
        notes.whereType<Map>().where((n) => n['upright'] != false).length;
  }
  final zero = counts[0] ?? 0;
  var bestTurns = 0;
  var bestCount = zero;
  for (final t in const [1, 2, 3]) {
    final c = counts[t] ?? 0;
    if (c > bestCount) {
      bestCount = c;
      bestTurns = t;
    }
  }
  return bestTurns != 0 && bestCount >= 6 && bestCount > zero ? bestTurns : 0;
}

Future<ui.Image> _rotateUiImage(ui.Image src, int turns) async {
  final w = src.width, h = src.height;
  final swap = turns == 1 || turns == 3;
  final outW = swap ? h : w, outH = swap ? w : h;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  switch (turns) {
    case 1:
      canvas..translate(h.toDouble(), 0)..rotate(math.pi / 2);
    case 2:
      canvas..translate(w.toDouble(), h.toDouble())..rotate(math.pi);
    case 3:
      canvas..translate(0, w.toDouble())..rotate(-math.pi / 2);
  }
  canvas.drawImage(src, Offset.zero, Paint()..filterQuality = FilterQuality.medium);
  final pic = recorder.endRecording();
  try {
    return await pic.toImage(outW, outH);
  } finally {
    pic.dispose();
  }
}

void _drawRotatedWindow(
  Canvas canvas,
  ui.Image image,
  Rect r,
  double ratio,
  int turns, {
  IsoDeskewTransform? deskew,
}) {
  if (deskew != null) {
    canvas.drawColor(Colors.white, BlendMode.src);
  }
  canvas..scale(ratio)..translate(-r.left, -r.top);
  final dw = (deskew?.deskewW ?? image.width).toDouble();
  final dh = (deskew?.deskewH ?? image.height).toDouble();
  switch (turns) {
    case 1:
      canvas..translate(dh, 0)..rotate(math.pi / 2);
    case 2:
      canvas..translate(dw, dh)..rotate(math.pi);
    case 3:
      canvas..translate(0, dw)..rotate(-math.pi / 2);
  }
  if (deskew != null) {
    canvas..translate(dw / 2.0, dh / 2.0)..rotate(-deskew.angleRad);
    canvas.drawImage(
      image,
      Offset(-image.width / 2.0, -image.height / 2.0),
      Paint()..filterQuality = ratio > 1 ? FilterQuality.high : FilterQuality.medium,
    );
  } else {
    canvas.drawImage(image, Offset.zero, Paint()..filterQuality = FilterQuality.medium);
  }
}

Offset _unrotateNorm(Offset p, int turns) => switch (turns) {
  1 => Offset(p.dy, 1 - p.dx),
  2 => Offset(1 - p.dx, 1 - p.dy),
  3 => Offset(1 - p.dy, p.dx),
  _ => p,
};

/// Targeted local OCR around inline valve/fitting gaps along a traced route.
/// Adds non-pipe component dimensions (such as 146 mm valve bodies) to [all]
/// without ever creating or altering pipe segments in [prints].
Future<void> _readValveBodyLabels(
  ui.ImageDescriptor desc,
  Map raw,
  IsoTracedRoute route,
  List<OfflineIsoPrint> prints,
  Map<double, List<Rect>> all, {
  double deskewAngleDeg = 0,
  IsoPhotoNormalization? photoNorm,
}) async {
  if (route.valves.isEmpty || desc.width * desc.height > 64000000) return;
  final existing = matchValveBodyDimensions(route, all, prints);
  final matchedIndices = {
    for (final vb in existing)
      if (vb.valveIndex != null) vb.valveIndex!,
  };
  final pending = <int>[
    for (int i = 0; i < route.valves.length; i++)
      if (!matchedIndices.contains(i)) i,
  ];
  if (pending.isEmpty) return;
  final capped = pending.take(6).toList();
  final long = math.max(desc.width, desc.height);
  final scale = math.min(
      1.0, math.min(6400 / long, math.sqrt(28000000 / (desc.width * desc.height))));
  final tw = (desc.width * scale).floor(), th = (desc.height * scale).floor();
  if (tw < 64 || th < 64) return;

  final turns = _dominantDetailTurns(raw);
  final uprightX = switch (turns) {
    1 => const Offset(0, -1),
    2 => const Offset(-1, 0),
    3 => const Offset(0, 1),
    _ => const Offset(1, 0),
  };

  final codec = await desc.instantiateCodec(targetWidth: tw, targetHeight: th);
  final ui.Image decodedValveImage;
  try {
    decodedValveImage = (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
  final ui.Image rawImage;
  if (photoNorm != null) {
    try {
      rawImage = await _normalizeUiImage(decodedValveImage, photoNorm);
    } finally {
      decodedValveImage.dispose();
    }
  } else {
    rawImage = decodedValveImage;
  }
  final ui.Image image;
  if (deskewAngleDeg != 0) {
    try {
      image = await _deskewUiImage(rawImage, deskewAngleDeg);
    } finally {
      rawImage.dispose();
    }
  } else {
    image = rawImage;
  }
  try {
    Offset px(Offset p) => Offset(p.dx * image.width, p.dy * image.height);
    // Keep a fixed OCR canvas but give small callouts on lower-density
    // sheets enough pixels to separate their digits from the leader.
    const cellW = 520, cellH = 440;
    final calloutZoom = (12000 / math.max(tw, th)).clamp(2.0, 3.0).toDouble();
    Future<void> readAtlas(double zoom, List<int> indices) async {
      final strips = <({
        int valveIdx,
        Offset center,
        Offset dirU,
        Rect cell,
        Offset dimMid,
      })>[];

      for (final vi in indices) {
        final gap = route.valves[vi];
        final a = px(gap.a), b = px(gap.b);
        final d = b - a;
        final len = d.distance;
        if (len < 4) continue;
        final u = d / len;
        final n = Offset(-u.dy, u.dx);
        var off = 0.0;
        if (gap.beforeSegment >= 1 && gap.beforeSegment <= route.segments.length) {
          final seg = route.segments[gap.beforeSegment - 1];
          final span = seg.print.witness.span;
          final pipe = seg.print.witness.pipe;
          final spanMid = (px(span.a) + px(span.b)) / 2;
          final pipeMid = (px(pipe.a) + px(pipe.b)) / 2;
          off = (spanMid - pipeMid).dx * n.dx + (spanMid - pipeMid).dy * n.dy;
        }
        final outSign = off >= 0 ? 1.0 : -1.0;
        final dimMid = (a + b) / 2 + n * off;
        final center = dimMid + n * (outSign * 22);
        final dirs = <Offset>[u, -u];
        if ((u.dx * uprightX.dx + u.dy * uprightX.dy).abs() < .95) {
          dirs.add(uprightX);
        }
        for (final dirU in dirs) {
          final idx = strips.length;
          final col = idx % 3, row = idx ~/ 3;
          strips.add((
            valveIdx: vi,
            center: center,
            dirU: dirU,
            cell: Rect.fromLTWH(
                col * cellW.toDouble(), row * cellH.toDouble(), cellW.toDouble(), cellH.toDouble()),
            dimMid: dimMid,
          ));
        }
      }
      if (strips.isEmpty) return;

      final cols = math.min(3, strips.length);
      final rows = (strips.length + 2) ~/ 3;
      final atlasW = cols * cellW, atlasH = rows * cellH;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..drawColor(Colors.white, BlendMode.src);
      final paint = Paint()..filterQuality = FilterQuality.medium;
      for (final s in strips) {
        canvas.save();
        canvas.clipRect(s.cell);
        canvas.translate(s.cell.center.dx, s.cell.center.dy);
        canvas.scale(zoom);
        canvas.rotate(-s.dirU.direction);
        canvas.drawImage(image, -s.center, paint);
        canvas.restore();
      }
      final pic = recorder.endRecording();
      final ui.Image bmp;
      try {
        bmp = await pic.toImage(atlasW, atlasH);
      } finally {
        pic.dispose();
      }
      final ByteData? png;
      try {
        png = await bmp.toByteData(format: ui.ImageByteFormat.png);
      } finally {
        bmp.dispose();
      }
      if (png == null) return;
      final ocr = await localWords(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
        uprightOnly: true,
        bundledOnly: true,
      );
      if (ocr == null || ocr['notes'] is! List) return;

      bool hitsPipeBox(Rect box) => prints.any(
          (p) => p.box.overlaps(box) || (p.box.center - box.center).distance < .008);
      final bestByValve = <int, ({double mm, Rect box, double dist})>{};

      for (final note in (ocr['notes'] as List).whereType<Map>()) {
        if (note['upright'] == false || note['text'] is! String) continue;
        final text = (note['text'] as String).trim();
        if (!RegExp(r'^[1-9]\d{1,3}$').hasMatch(text)) continue;
        final mm = plainIsoNumber(text);
        final xy = note['box'];
        if (mm == null || mm < 30 || mm > 800 || xy is! List || xy.length != 4) {
          continue;
        }
        final v = xy.cast<num>();
        final r = Rect.fromLTRB(
            v[0].toDouble(), v[1].toDouble(), v[2].toDouble(), v[3].toDouble());
        final strip = strips.where((s) => s.cell.contains(r.center)).singleOrNull;
        if (strip == null) continue;
        // Reject clipped edge reads.
        final safe = strip.cell.deflate(4);
        if (!safe.contains(r.topLeft) || !safe.contains(r.bottomRight)) continue;
        final perp = Offset(-strip.dirU.dy, strip.dirU.dx);
        Offset restore(Offset pt) {
          final rel = (pt - strip.cell.center) / zoom;
          final imgPt = strip.center + strip.dirU * rel.dx + perp * rel.dy;
          return Offset(imgPt.dx / image.width, imgPt.dy / image.height);
        }
        final normBox = Rect.fromPoints(restore(r.topLeft), restore(r.bottomRight))
            .expandToInclude(
                Rect.fromPoints(restore(r.bottomLeft), restore(r.topRight)));
        if (!normBox.isFinite || normBox.isEmpty ||
            normBox.left < 0 || normBox.top < 0 || normBox.right > 1 || normBox.bottom > 1 ||
            hitsPipeBox(normBox)) {
          continue;
        }
        if (route.nearestValve(normBox.center, maxDistance: .05) != strip.valveIdx) {
          continue;
        }
        final dimNorm = Offset(strip.dimMid.dx / image.width, strip.dimMid.dy / image.height);
        final scoreDist = (normBox.center - dimNorm).distance;
        final prev = bestByValve[strip.valveIdx];
        if (prev == null || scoreDist < prev.dist) {
          bestByValve[strip.valveIdx] = (mm: mm, box: normBox, dist: scoreDist);
        }
      }

      for (final found in bestByValve.values) {
        (all[found.mm] ??= []).add(found.box);
      }
    }

    // Never replace a successful read or borrow an adjacent valve's
    // dimension. Only unresolved gaps warrant another local OCR pass.
    await readAtlas(2.0, capped);
    for (final zoom in [
      if (calloutZoom > 2) calloutZoom,
      if (calloutZoom >= 2.5 && calloutZoom < 2.95) 3.0 else 2.5,
    ]) {
      final seen = matchValveBodyDimensions(route, all, prints)
          .map((label) => label.valveIndex).toSet();
      final missing = capped.where((i) => !seen.contains(i)).toList();
      if (missing.isEmpty) break;
      await readAtlas(zoom, missing);
    }
  } catch (_) {
    // Optional valve-body read never blocks pipe dimension output.
  } finally {
    image.dispose();
  }
}

Future<ui.Image> _uiImageFromRgba(Uint8List rgba, int width, int height) {
  final c = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    rgba,
    width,
    height,
    ui.PixelFormat.rgba8888,
    c.complete,
  );
  return c.future;
}

Future<ui.Image> _normalizeUiImage(
    ui.Image src, IsoPhotoNormalization norm) async {
  final data = await src.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (data == null) return src.clone();
  final rgba =
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  norm.applyRgba(rgba, src.width, src.height);
  return _uiImageFromRgba(rgba, src.width, src.height);
}

Future<ui.Image> _deskewUiImage(ui.Image src, double angleDeg) async {
  final t = IsoDeskewTransform(
      origW: src.width, origH: src.height, angleDeg: angleDeg);
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawColor(Colors.white, BlendMode.src);
  canvas.translate(t.deskewW / 2.0, t.deskewH / 2.0);
  canvas.rotate(-t.angleRad);
  canvas.drawImage(
    src,
    Offset(-src.width / 2.0, -src.height / 2.0),
    Paint()..filterQuality = FilterQuality.medium,
  );
  final pic = recorder.endRecording();
  try {
    return await pic.toImage(t.deskewW, t.deskewH);
  } finally {
    pic.dispose();
  }
}
