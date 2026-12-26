import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;
import 'iso_dimension_dots.dart';
import 'iso_dimension_marks.dart';
import 'iso_label_atlas.dart';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../features/pid_model/pid_project.dart' show localWords, PidNote;
import '../features/pid_model/pid_focus_scan.dart' show unrotateFocusNote;
import '../features/pid_model/pid_ocr_progress.dart' show PidOcrProgress;
import 'local_iso_dimensions.dart';
import 'iso_deskew.dart' show IsoDeskewTransform, estimateIsoSkewDegrees;
import 'iso_photo_normalize.dart' show IsoPhotoNormalization, analyzeIsoPhotoLighting;
import 'iso_route_tracer.dart' show IsoTracedRoute, matchValveBodyDimensions, traceIsoRoute;
import 'iso_scanner_ai.dart';
import 'iso_read_deadline.dart';
import 'scan_geometry.dart' show Vec3, axisVector, directionVector, skewLengthMm;
import 'scan_to_project.dart'
    show
        scanComponentSizes,
        scanDimensionMismatch,
        scanUsesProjection,
        scanDimensionMm,
        kDimensionTextToleranceMm;

part 'iso_fork_hints.dart';
part 'iso_ink_snapshot.dart';
part 'offline_iso_prints.dart';
part 'iso_detail_read.dart';

/// Unitless prints are search candidates only. Never strip a DN prefix,
/// a diameter sign, a degree sign, a tolerance or a unit from another system.
double? plainIsoNumber(String text) {
  final match = RegExp(
    r'^(?:(?:L\s*=|S[1-9]\d{0,2}\s*[:=])\s*)?([1-9]\d{0,5}(?:[.,]\d{1,2})?)$',
    caseSensitive: false,
  ).firstMatch(text.trim());
  return match == null ? null : localIsoMm(match[1]!);
}

/// Keep transient locations in the original sheet's coordinate system.
/// No location is a quantity, an endpoint or a confirmed cut.
Map<double, List<Rect>> localIsoHints(Map raw, int width, int height,
    {bool allowPlain = false,
    IsoLocations? observed,
    List<Rect> angleLabels = const []}) {
  final hints = <double, List<Rect>>{};
  final ambiguous = <double>{};
  final options = raw['orientations'];
  for (final pass in options is List ? options.whereType<Map>() : [raw]) {
    final notes = pass['notes'];
    if (notes is! List) continue;
    for (final note in notes.whereType<Map>()) {
      final text = note['text'];
      if (text is! String || note['upright'] == false) continue;
      final mm = localDimensions([text]).firstOrNull ??
          (allowPlain ? plainIsoNumber(text) : null);
      if (mm == null ||
          (hints.length >= (allowPlain ? 180 : 60) && !hints.containsKey(mm))) {
        continue;
      }
      final box = note['box'], turns = pass['turns'];
      Rect? area;
      if (turns is int &&
          turns >= 0 &&
          turns < 4 &&
          box is List &&
          box.length == 4 &&
          box.every((n) => n is num && n.isFinite) &&
          width > 0 &&
          height > 0) {
        final xy = box.cast<num>().map((v) => v.toDouble()).toList();
        final printed = Rect.fromLTRB(xy[0], xy[1], xy[2], xy[3]);
        final b =
            unrotateFocusNote(PidNote(text, printed), turns, width, height).box;
        if (!printed.isEmpty &&
            b.left >= 0 &&
            b.top >= 0 &&
            b.right <= width &&
            b.bottom <= height) {
          area = Rect.fromLTRB(b.left / width, b.top / height, b.right / width,
              b.bottom / height);
        }
      }
      final center = area?.center;
      if (center != null && angleLabels.any((r) => r.contains(center))) {
        continue;
      }
      final places = hints.putIfAbsent(mm, () => []);
      if (ambiguous.contains(mm)) continue;
      if (area == null) {
        ambiguous.add(mm);
        continue;
      }
      // A repeated pass on the same print is one location. If two boxes
      // overlap without agreeing, a numbered jump would be misleading.
      final matches = places.where(area.overlaps).toList();
      if (matches.isEmpty && places.length < 32) {
        places.add(area);
      } else if (matches.length != 1 ||
          !matches.single.contains(area.center) ||
          !area.contains(matches.single.center)) {
        ambiguous.add(mm);
      }
    }
  }
  if (observed != null) {
    for (final entry in hints.entries) {
      observed[entry.key] = List.of(entry.value);
    }
  }
  // The same ink can produce two readings after rotation (e.g. 600 and
  // 900). Neither reading has a reliable target in that case.
  final located = <(double, Rect)>[];
  for (final entry in hints.entries) {
    for (final box in entry.value) {
      for (final (other, prior) in located) {
        if (other != entry.key &&
            prior.contains(box.center) &&
            box.contains(prior.center)) {
          ambiguous.addAll([other, entry.key]);
        }
      }
      located.add((entry.key, box));
    }
  }
  for (final entry in hints.entries) {
    final places = entry.value;
    if (ambiguous.contains(entry.key)) {
      places.clear();
    } else {
      places.sort((a, b) {
        final row = a.top.compareTo(b.top);
        return row == 0 ? a.left.compareTo(b.left) : row;
      });
    }
  }
  return hints;
}

typedef _PageWord = ({Rect box, double? mm, bool upright});

Map<int, List<_PageWord>> _isoPageTurns(Map raw, int width, int height) {
  final passes = raw['orientations'];
  if (passes is! List || passes.length != 4 || width <= 0 || height <= 0) {
    return const {};
  }
  final turns = <int, List<_PageWord>>{};
  for (final pass in passes.whereType<Map>()) {
    final turn = pass['turns'], notes = pass['notes'];
    if (turn is! int || turn < 0 || turn > 3 || turns.containsKey(turn) ||
        notes is! List || notes.length > 400) {
      return const {};
    }
    final row = turns[turn] = [];
    for (final note in notes.whereType<Map>()) {
      final text = note['text'], coords = note['box'];
      if (text is! String || coords is! List || coords.length != 4 ||
          !coords.every((v) => v is num && v.isFinite)) {
        continue;
      }
      final xy = coords.cast<num>().map((v) => v.toDouble()).toList();
      final r = Rect.fromLTRB(xy[0], xy[1], xy[2], xy[3]);
      if (r.isEmpty) continue;
      final b = unrotateFocusNote(PidNote(text, r), turn, width, height).box;
      if (b.left < 0 || b.top < 0 || b.right > width || b.bottom > height) {
        continue;
      }
      row.add((
        box: Rect.fromLTRB(b.left / width, b.top / height, b.right / width, b.bottom / height),
        mm: localIsoMm(text) ?? localDimensions([text]).firstOrNull,
        upright: note['upright'] == true,
      ));
    }
  }
  return turns;
}

/// Explanatory evidence for the magnifier only. A rotated crop can
/// misread a whole number. Keep both choices and expose the consistent
/// full-sheet reading only when four different rotations agree in place.
IsoLocations consistentIsoPageReads(Map raw, int width, int height) {
  final turns = _isoPageTurns(raw, width, height);
  if (turns.length != 4) return const {};
  final result = <double, List<Rect>>{};
  for (final first in turns[0]!) {
    final mm = first.mm;
    if (mm == null) continue;
    var upright = false;
    var shared = first.box;
    for (final row in turns.values) {
      final hit = row.where((item) => item.box.contains(first.box.center) ||
          first.box.contains(item.box.center)).singleOrNull;
      if (hit == null || hit.mm != mm || !hit.box.contains(first.box.center) ||
          !first.box.contains(hit.box.center)) {
        shared = Rect.zero;
        break;
      }
      shared = shared.intersect(hit.box);
      upright |= hit.upright;
    }
    if (upright && !shared.isEmpty) (result[mm] ??= []).add(shared);
  }
  return result;
}

/// ML Kit can drop the leading digit of a vertical label in the one
/// orientation tagged upright. A longer reading must agree with the
/// rectified crop and two independent page turns at that exact gap.
/// Return it ONLY as a conflict with an existing shorter number.
Map<IsoDotLine, ({double mm, Rect box})> disputedIsoPrefixes(
    List<({IsoDotLine span, Rect box, double mm})> crops,
    IsoInspection inspection, Map raw, Map combined, int width, int height) {
  if (crops.isEmpty) return const {};
  final turns = _isoPageTurns(raw, width, height);
  if (turns.length != 4) return const {};
  final clear = localIsoHints(combined, width, height,
      allowPlain: true, angleLabels: inspection.angleLabels);
  final lines = [...inspection.sheet.lines, ...inspection.gaps.keys];
  final result = <IsoDotLine, ({double mm, Rect box})>{};
  for (final crop in crops) {
    final span = crop.span;
    final box = crop.box;
    if (!inspection.gaps.containsKey(span) || box.isEmpty ||
        isoPrintedSpan(lines, box.center) != span ||
        inspection.angleLabels.any((r) => r.contains(box.center)) ||
        !crop.mm.isFinite || crop.mm < 100 || crop.mm != crop.mm.truncateToDouble()) {
      continue;
    }
    final hits = <_PageWord>[];
    for (final page in turns.values) {
      final hit = page.where((s) => s.box.contains(box.center) ||
          box.contains(s.box.center)).singleOrNull;
      if (hit == null || hit.mm == null || !hit.box.contains(box.center) ||
          !box.contains(hit.box.center) ||
          isoPrintedSpan(lines, hit.box.center) != span) {
        break;
      }
      hits.add(hit);
    }
    if (hits.length != 4 || hits.where((s) => s.mm == crop.mm).length < 2) continue;
    final short = hits.where((s) => s.upright).map((s) => s.mm).toSet().singleOrNull;
    if (short == null || localIsoNumber(crop.mm) != '1${localIsoNumber(short)}' ||
        hits.any((s) => s.mm != short && s.mm != crop.mm) ||
        clear[short]?.where((r) => r.contains(box.center) &&
            box.contains(r.center) && isoPrintedSpan(lines, r.center) == span)
            .singleOrNull == null) {
      continue;
    }
    result[span] = (mm: crop.mm, box: box);
  }
  return result;
}

/// ML Kit can mark an entire strip sheet as rotated. A sideways crop
/// can corroborate an independently located print but cannot add a number.
/// Both witness lines and the actual pipe were checked by inspectIsoLabels.
Set<IsoDotLine> corroboratedIsoGaps(
  List<({IsoDotLine span, Rect box, double mm})> crops,
  IsoInspection inspection,
  Map page,
  int width,
  int height,
) {
  if (crops.isEmpty || width <= 0 || height <= 0) return {};
  final clear = localIsoHints(page, width, height,
      allowPlain: true, angleLabels: inspection.angleLabels);
  final lines = [...inspection.sheet.lines, ...inspection.gaps.keys];
  final matches = <IsoDotLine>{};
  for (final crop in crops) {
    final box = crop.box;
    if (!inspection.gaps.containsKey(crop.span) ||
        box.isEmpty || isoPrintedSpan(lines, box.center) != crop.span) {
      continue;
    }
    final hits = clear[crop.mm]?.where((r) =>
        r.contains(box.center) && box.contains(r.center) &&
        isoPrintedSpan(lines, r.center) == crop.span);
    if (hits?.singleOrNull != null) matches.add(crop.span);
  }
  return matches;
}

/// Some Android scans return only one line from an entire sheet of
/// small strips. Recover missing gaps using the original page rotations.
/// An upside-down detection is only a second witness, never a new value.
Set<IsoDotLine> repeatedIsoGaps(IsoInspection inspection, Map raw, Map combined,
    int width, int height, Set<IsoDotLine> confirmed) {
  final rotations = raw['orientations'];
  if (rotations is! List || rotations.length < 2 ||
      inspection.gaps.length <= confirmed.length || width <= 0 || height <= 0) {
    return {};
  }
  final lines = [...inspection.sheet.lines, ...inspection.gaps.keys];
  final clear = localIsoHints(combined, width, height,
      allowPlain: true, angleLabels: inspection.angleLabels);
  final turns = <IsoDotLine, Set<int>>{};
  final values = <IsoDotLine, double>{};
  final upright = <IsoDotLine>{};
  final rejected = <IsoDotLine>{};
  Offset pixel(Offset p) => Offset(p.dx * width, p.dy * height);
  for (final pass in rotations.whereType<Map>()) {
    final turn = pass['turns'], notes = pass['notes'];
    if (turn is! int || turn < 0 || turn > 3 || notes is! List) continue;
    for (final note in notes.whereType<Map>()) {
      final text = note['text'], coords = note['box'];
      if (text is! String || coords is! List || coords.length != 4 ||
          !coords.every((v) => v is num && v.isFinite)) {
        continue;
      }
      final xy = coords.cast<num>().map((v) => v.toDouble()).toList();
      final rect = Rect.fromLTRB(xy[0], xy[1], xy[2], xy[3]);
      if (rect.isEmpty) continue;
      final box = unrotateFocusNote(PidNote(text, rect), turn, width, height).box;
      final center = Offset(box.center.dx / width, box.center.dy / height);
      final span = isoPrintedSpan(lines, center);
      final gap = inspection.gaps[span];
      if (span == null || gap == null || confirmed.contains(span)) continue;
      final a = pixel(span.a), b = pixel(span.b);
      final mid = (a + b) / 2 + (b - a) * (gap.shift / (b - a).distance);
      if (!box.contains(mid)) continue;
      final mm = localIsoMm(text);
      if (mm == null || (values[span] != null && values[span] != mm)) {
        rejected.add(span);
        continue;
      }
      values[span] = mm;
      // Require a whole label, centred well inside the measured break.
      if ((box.center - mid).distance > gap.halfWidth * .28 ||
          box.longestSide > gap.halfWidth * 2 ||
          box.longestSide < gap.halfWidth * .6 ||
          box.left < 0 || box.top < 0 ||
          box.bottom > height || box.right > width) {
        continue;
      }
      final label = clear[mm]?.where((r) =>
          r.contains(center) && box.contains(pixel(r.center)) &&
          isoPrintedSpan(lines, r.center) == span).singleOrNull;
      if (label == null) continue;
      turns.putIfAbsent(span, () => {}).add(turn);
      if (note['upright'] == true) upright.add(span);
    }
  }
  return {
    for (final span in upright)
      if (!rejected.contains(span) && turns[span]!.length >= 2) span,
  };
}

typedef _IsoPrefix = ({String text, Rect box, Offset axis});

/// One native call per side for the small label strips. Only accept whole
/// numbers or explicit dimensions next to a single verified witness line.
/// A crop is never used to reclassify a raw DN, angle or tolerance.
Future<List<Map>?> _readStrips(
    ui.Image image, IsoInspection inspection, Set<IsoDotLine> confirmed,
    List<({IsoDotLine span, Rect box, double mm})> rotated,
    Set<IsoDotLine> unread,
    Map<IsoDotLine, Set<bool>> directions,
    {bool below = false,
    Set<IsoDotLine> resampled = const {},
    Map<IsoDotLine, _IsoPrefix>? prefixes}) async {
  try {
    final w = image.width, h = image.height;
    final gaps = inspection.gaps;
    final lines = [...inspection.sheet.lines, ...gaps.keys];
    final atlas = IsoLabelAtlas.layout(lines, w, h, gaps: gaps, below: below,
        resampled: resampled,
        retryAbove: below ? unread : const {},
        checkPrefix: prefixes?.keys.toSet() ?? const {},
        retryBelow: below ? {
          for (final line in unread)
            if (inspection.sheet.pipes.keys.any((other) => other != line &&
                (line.a == other.a || line.a == other.b ||
                 line.b == other.a || line.b == other.b))) line,
        } : const {},
        retryGaps: below ? gaps.keys.toSet().difference(confirmed) : const {});
    if (atlas == null) return [];
    final bytes = await atlas.raster(image, resampled: resampled);
    if (bytes == null) return null;
    final result =
        await localWords(bytes, uprightOnly: true, bundledOnly: true);
    if (result == null || result['turns'] != 0 || result['notes'] is! List) {
      return null;
    }
    final out = <Map>[];
    ByteData? pixels;
    for (final n in (result['notes'] as List).whereType<Map>()) {
      final xy = n['box'], text = n['text'];
      if (text is! String ||
          xy is! List ||
          xy.length != 4 ||
          !xy.every((x) => x is num && x.isFinite)) {
        continue;
      }
      final mm = plainIsoNumber(text) ?? localDimensions([text]).firstOrNull;
      if (mm == null) continue;
      final sideways = n['upright'] == false;
      if (sideways && (below || gaps.isEmpty)) continue;
      final v = xy.cast<num>();
      final rect = Rect.fromLTRB(
          v[0].toDouble(), v[1].toDouble(), v[2].toDouble(), v[3].toDouble());
      final strip = atlas.strips
          .where((s) => s.bounds.contains(rect.center))
          .singleOrNull;
      var restored = strip?.restoreBox(rect);
      final padded = restored == null;
      if (padded &&
          strip != null &&
          strip.gap == null &&
          !sideways &&
          w * h <= 4194304 &&
          inspection.sheet.pipes.containsKey(strip.line)) {
        pixels ??= await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (pixels != null) {
          restored = strip.restorePaddedBox(rect, pixels, w, h);
        }
      }
      if (restored == null ||
          restored.left < 0 ||
          restored.top < 0 ||
          restored.right > w ||
          restored.bottom > h) {
        continue;
      }
      final label = Offset(restored.center.dx / w, restored.center.dy / h);
      final span = strip?.gap != null && w * h > 4194304
          ? _inlineDetailSpan(lines, label, (line) => gaps[line]?.compact == true)
          : isoPrintedSpan(lines, label);
      if (span == null ||
          padded && strip?.line != span ||
          strip?.retry != null && strip?.retry != span) {
        continue;
      }
      if (sideways) {
        if (strip?.gap == span) {
          rotated.add((
            span: span,
            mm: mm,
            box: Rect.fromLTRB(restored.left / w, restored.top / h,
                restored.right / w, restored.bottom / h),
          ));
        }
        continue;
      }
      // A sloping 1 may look like a 7 at native resolution. A second
      // scale is allowed to raise a conflict at the same ink, never to
      // supply a new measurement, change its suffix or override the first.
      if (strip != null && strip.line == span && strip.gap == null) {
        if (!below &&
            prefixes != null &&
            inspection.sheet.pipes.containsKey(span) &&
            RegExp(r'^[17][0-9]{2,4}$').hasMatch(text)) {
          prefixes[span] = (text: text, box: restored, axis: strip.unit);
        }
        if (strip.retry != null && strip.zoom > 1) {
          final first = prefixes?[span];
          if (first == null ||
              first.axis != strip.unit ||
              !RegExp(r'^[17][0-9]{2,4}$').hasMatch(text) ||
              text == first.text ||
              text.substring(1) != first.text.substring(1) ||
              !restored.contains(first.box.center) ||
              !first.box.contains(restored.center)) {
            continue;
          }
        }
      }
      // Record only the direction in which a centred strip was readable.
      // Opposite reads cancel one another. This is display metadata only.
      if (strip?.line == span) {
        final d = span.b - span.a;
        final u = strip!.unit;
        (directions[span] ??= {}).add(u.dx * d.dx * w + u.dy * d.dy * h > 0);
      }
      if (!below) unread.remove(span);
      // Do not validate a gap with text from an adjacent crop.
      if (strip?.gap != null || gaps.containsKey(span)) {
        if (strip?.gap != span) continue;
        confirmed.add(span);
      }
      out.add({
        'text': text,
        'box': [restored.left, restored.top, restored.right, restored.bottom]
      });
    }
    return out;
  } catch (_) {
    return null;
  }
}

// The normal search band also allows labels above or below a line.
// On a dense sheet two short dimension lines around a turn can share
// that band. Only resolve this when *both* have their own inline gap,
// the print is centred in exactly one, and the other is well clear.
IsoDotLine? _inlineDetailSpan(List<IsoDotLine> lines, Offset label,
    bool Function(IsoDotLine) hasPrint, {
    Set<IsoDotLine> headerEnds = const {},
    bool Function(IsoDotLine)? hasPipe,
}) {
  final ordinary = isoPrintedSpan(lines, label);
  if (ordinary != null) return ordinary;
  IsoDotLine? exact;
  final peers = <IsoDotLine>[];
  for (final l in lines) {
    if (isoPrintedSpan([l], label) == null) continue;
    final d = l.b - l.a;
    final mid = (l.a + l.b) / 2;
    if ((mid - label).distance < math.min(.006, d.distance * .10)) {
      if (exact != null || !hasPrint(l)) return null;
      exact = l;
    } else {
      final cross = d.dx * (label.dy - mid.dy) - d.dy * (label.dx - mid.dx);
      if (cross.abs() < d.distance * .022) return null;
      peers.add(l);
    }
  }
  if (exact == null || peers.isEmpty) return null;
  final axis = exact.b - exact.a;
  for (final peer in peers) {
    // At a confirmed header the long dimension on the main may fall
    // inside the broad search band. It cannot own this centred label
    // if it has no linked pipe and the print is well clear of its axis.
    if (!hasPrint(peer) &&
        (!headerEnds.contains(exact) || hasPipe?.call(peer) != false)) {
      return null;
    }
    final v = peer.b - peer.a;
    if ((v.dx * axis.dy - v.dy * axis.dx).abs() <
        v.distance * axis.distance * .45) {
      return null;
    }
  }
  return exact;
}

typedef _ImageEvidence = (IsoInspection, List<IsoDotLine>,
    Map<IsoDotLine, IsoDotLine>, Map<IsoDotLine, Rect>, Set<IsoDotLine>);

IsoLocations _withoutFragments(IsoLocations source, Iterable<Rect> partial) {
  if (partial.isEmpty) return source;
  final kept = <double, List<Rect>>{};
  for (final entry in source.entries) {
    final boxes = entry.value.where(
        (box) => !partial.any((p) => p.contains(box.center))).toList();
    // An empty list can represent a pre-existing disputed reading.
    if (boxes.isNotEmpty || entry.value.isEmpty) kept[entry.key] = boxes;
  }
  return kept;
}

_ImageEvidence _inspectWithOutlets(({Uint8List rgba, int width, int height}) photo) {
  final starts = <IsoDotLine>[];
  final blank = <IsoDotLine, IsoDotLine>{};
  final partial = <IsoDotLine, Rect>{};
  final headers = <IsoDotLine>{};
  final inspection = inspectIsoLabels(photo, headerEnds: headers, outletStarts: starts,
      blankSpans: blank, partialLabels: partial);
  return (inspection, starts, blank, partial, headers);
}

Future<_ImageEvidence> _detectDots(ui.Image image) async {
  const empty = ((
    sheet: (lines: <IsoDotLine>[], pipes: <IsoDotLine, IsoDotLine>{}),
    gaps: <IsoDotLine, IsoGap>{},
    offsets: <IsoOffsetPath>[],
    angleLabels: <Rect>[]
  ), <IsoDotLine>[], <IsoDotLine, IsoDotLine>{}, <IsoDotLine, Rect>{}, <IsoDotLine>{});
  try {
    if (image.width * image.height > 4194304) return empty;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return empty;
    return await compute(_inspectWithOutlets, (
      rgba: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      width: image.width,
      height: image.height
    ));
  } catch (_) {
    return empty;
  }
}

/// Choose one raster for both local OCR and line detection. Compact photos
/// can shrink a whole arrowhead to eight pixels. Only change scale when the
/// second pass recovers more complete spans without losing existing evidence.
/// Both passes use normalized sheet coordinates. The caller owns the returned
/// image only when it differs from [source].
Future<(ui.Image, _ImageEvidence)> _isoReadingFrame(ui.Image source) async {
  final original = await _detectDots(source);
  final side = math.max(source.width, source.height);
  if (side >= 1200 || side < 480 || original.$4.isNotEmpty ||
      original.$1.offsets.isNotEmpty ||
      original.$1.angleLabels.isNotEmpty) {
    return (source, original);
  }
  final scale = math.min(2.0, 1360 / side);
  final w = (source.width * scale).round();
  final h = (source.height * scale).round();
  ui.Image? enlarged;
  try {
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..scale(w / source.width, h / source.height)
      ..drawImage(source, Offset.zero, Paint()..filterQuality = FilterQuality.medium);
    final picture = recorder.endRecording();
    try {
      enlarged = await picture.toImage(w, h);
    } finally {
      picture.dispose();
    }
    final candidate = await _detectDots(enlarged);
    if (prefersLargerIsoFrame(original.$1, candidate.$1)) {
      final result = enlarged;
      enlarged = null;
      return (result, candidate);
    }
  } catch (_) {
    // The full-size camera path and original evidence remain available.
  } finally {
    enlarged?.dispose();
  }
  return (source, original);
}

/// Rectify the two common diagonal text directions for readers that miss
/// them. Transform all four corners back to the original *pixel* space
/// before merging passes, including padding and any downscaling.
Future<({Map raw, IsoSheetLines sheet, bool complete,
    Map<IsoDotLine, bool> directions})> _diagonalPasses(
    ui.Image image, Map raw, IsoInspection inspection,
    {bool Function(IsoReadStage)? advance}) async {
  final w = image.width, h = image.height;
  final passes = raw['orientations'];
  final result = <Map>[if (passes is List) ...passes.whereType<Map>() else raw];
  final confirmed = <IsoDotLine>{};
  void step(IsoReadStage stage) {
    if (advance?.call(stage) == false) throw StateError('ISO read expired');
  }
  step(IsoReadStage.above);
  final rotatedCrops = <({IsoDotLine span, Rect box, double mm})>[];
  // A faint baseline on slanted photos can join the digits. Re-read only
  // unresolved, physically witnessed lines with a 3 px inset in the same
  // second image. Keep the 1 px crop for digits printed very close to a line.
  final unread = inspection.sheet.pipes.keys.toSet();
  final directions = <IsoDotLine, Set<bool>>{};
  final prefixes = <IsoDotLine, _IsoPrefix>{};
  final above = await _readStrips(
      image, inspection, confirmed, rotatedCrops, unread, directions,
      prefixes: prefixes);
  // Text below the line needs the same reading direction, not a 180°
  // rotation of the digits. Keep both readings for conflict detection.
  step(IsoReadStage.below);
  final below = await _readStrips(
      image, inspection, confirmed, rotatedCrops, unread, directions,
      below: true, prefixes: prefixes);
  final focused = <Map>[...?above, ...?below];
  var diagonals = 0;
  if (focused.isNotEmpty) result.add({'turns': 0, 'notes': focused});
  final width = (w * math.sqrt(3) / 2 + h / 2).ceil();
  final height = (h * math.sqrt(3) / 2 + w / 2).ceil();
  final scale = math.min(1.0, 2048 / math.max(width, height));
  final outW = (width * scale).ceil(), outH = (height * scale).ceil();
  for (final angle in [-math.pi / 6, math.pi / 6]) {
    step(angle < 0 ? IsoReadStage.left : IsoReadStage.right);
    try {
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..drawColor(Colors.white, BlendMode.src)
        ..translate(outW / 2, outH / 2)
        ..rotate(angle)
        ..scale(scale)
        ..drawImage(image, Offset(-w / 2, -h / 2),
            Paint()..filterQuality = FilterQuality.medium);
      final pic = recorder.endRecording();
      final ui.Image rotated;
      try {
        rotated = await pic.toImage(outW, outH);
      } finally {
        pic.dispose();
      }
      final ByteData? data;
      try {
        data = await rotated.toByteData(format: ui.ImageByteFormat.png);
      } finally {
        rotated.dispose();
      }
      if (data == null) continue;
      final pass = await localWords(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          uprightOnly: true,
          bundledOnly: true);
      if (pass == null || pass['turns'] != 0 || pass['notes'] is! List) {
        continue;
      }
      Offset restore(Offset point) {
        final v = (point - Offset(outW / 2, outH / 2)) / scale;
        return Offset(w / 2 + v.dx * math.cos(angle) + v.dy * math.sin(angle),
            h / 2 - v.dx * math.sin(angle) + v.dy * math.cos(angle));
      }

      final notes = <Map>[];
      for (final note in (pass['notes'] as List).whereType<Map>()) {
        final box = note['box'];
        if (box is! List ||
            box.length != 4 ||
            !box.every((v) => v is num && v.isFinite)) {
          continue;
        }
        final n = box.cast<num>();
        final r = Rect.fromLTRB(
            n[0].toDouble(), n[1].toDouble(), n[2].toDouble(), n[3].toDouble());
        if (r.isEmpty) continue;
        final source = Rect.fromPoints(
                restore(r.topLeft), restore(r.bottomRight))
            .expandToInclude(
                Rect.fromPoints(restore(r.topRight), restore(r.bottomLeft)));
        if (source.left < 0 ||
            source.right > w ||
            source.top < 0 ||
            source.bottom > h) {
          continue;
        }
        // Do not re-read a rectified strip at an approximate 30°. The
        // lower fidelity diagonal pass often misreads a leading 1 as 7.
        // The original, full-page OCR still participates in conflict checks.
        if (focused.any((item) {
          final box = (item['box'] as List).cast<double>();
          final region = Rect.fromLTRB(box[0], box[1], box[2], box[3]);
          return region.contains(source.center) &&
              source.contains(region.center);
        })) {
          continue;
        }
        notes.add({
          ...note,
          'box': [source.left, source.top, source.right, source.bottom]
        });
      }
      result.add({'turns': 0, 'notes': notes});
      diagonals++;
    } catch (_) {
      // Retain the successful straight passes when extra recognition fails.
    }
  }
  final sheet = inspection.sheet;
  final combined = {'orientations': result};
  confirmed.addAll(corroboratedIsoGaps(rotatedCrops, inspection, combined, w, h));
  confirmed.addAll(repeatedIsoGaps(inspection, raw, combined, w, h, confirmed));
  final disputes = disputedIsoPrefixes(rotatedCrops, inspection, raw, combined, w, h);
  if (disputes.isNotEmpty) {
    // The overlap veto in localIsoHints keeps both out of the editable index.
    confirmed.addAll(disputes.keys);
    result.add({'turns': 0, 'notes': [
      for (final v in disputes.values)
        {'text': localIsoNumber(v.mm), 'box': [
          v.box.left * w, v.box.top * h, v.box.right * w, v.box.bottom * h,
        ]},
    ]});
  }
  return (
    raw: combined,
    directions: {
      for (final entry in directions.entries)
        if (entry.value.singleOrNull case final forward?) entry.key: forward,
    },
    complete: above != null && below != null && diagonals == 2 &&
        passes is List && passes.length == 4 &&
        passes.whereType<Map>().where((p) => p['notes'] is List)
            .map((p) => p['turns']).toSet().containsAll([0, 1, 2, 3]),
    sheet: (
      lines: [...sheet.lines, ...confirmed],
      pipes: {
        ...sheet.pipes,
        for (final l in confirmed) l: inspection.gaps[l]!.pipe
      },
    )
  );
}

/// Record only the affected run IDs. Never replace the model's measurement
/// with an OCR candidate, or associate two runs by length alone.
Set<String> conflictingIsoPrints(
    AiScanResult scan, IsoLocations observed, List<IsoDotLine> lines,
    {Set<String>? unlocated,
    List<Rect> angleLabels = const [],
    Set<String>? angleConflicts,
    List<Rect> partialLabels = const []}) {
  final conflicts = <String>{};
  for (final part in scan.segments) {
    if (part.userConfirmed || part.id.isEmpty) continue;
    // Evaluate the raw claims individually before hiding a double claim.
    final trace = IsoDimensionTrace._read(scan, part.id);
    if (trace == null) {
      // A disputed number on one marked span is reason to recheck a cut,
      // never proof that this span belongs to the pipe.
      if (!_checkablePrint(part) ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(scan.sourceHash ?? '')) {
        continue;
      }
      final mm = scanDimensionMm(part)!;
      final ink = observed[mm]?.singleOrNull;
      if (ink == null ||
          scan.segments.any((s) {
            if (s == part) return false;
            final other = scanDimensionMm(s);
            return other != null &&
                (other - mm).abs() <= kDimensionTextToleranceMm;
          })) {
        continue;
      }
      final span = isoPrintedSpan(lines, ink.center);
      if (span == null) continue;
      if (observed.entries.any((e) =>
          (e.key - mm).abs() > kDimensionTextToleranceMm &&
          e.value.any((box) =>
              ink.contains(box.center) &&
              box.contains(ink.center) &&
              isoPrintedSpan(lines, box.center) == span))) {
        conflicts.add(part.id);
        unlocated?.add(part.id);
      }
      continue;
    }
    if (partialLabels.any((r) => r.contains(trace.label))) {
      conflicts.add(part.id);
      unlocated?.add(part.id);
      continue;
    }
    if (angleLabels.any((r) => r.contains(trace.label))) {
      angleConflicts?.add(part.id);
      conflicts.add(part.id);
      unlocated?.add(part.id);
      continue;
    }
    if (scan.sharedPrints.contains(part.id) &&
        trace.match(observed[trace.mm] ?? const [], lines: lines) == null) {
      conflicts.add(part.id);
      unlocated?.add(part.id);
      continue;
    }
    final span = isoPrintedSpan(lines, trace.label) ??
        trace._offsetSpan(observed[trace.mm] ?? const [], lines);
    for (final entry in observed.entries) {
      if ((trace.mm - entry.key).abs() <= kDimensionTextToleranceMm) continue;
      final disagree = entry.value.any((box) {
        final printed = isoPrintedSpan(lines, box.center);
        if (span != null && printed != null && span != printed) return false;
        // An approximate trace alone must not pick a tag or the neighbour.
        // Require ink at the label, or conflicting passes on one marked line.
        if (box.contains(trace.label)) return true;
        if (span == null || span != printed) return false;
        return box.inflate(.018).contains(trace.label) ||
            (observed[trace.mm] ?? const <Rect>[]).any((other) =>
                box.contains(other.center) && other.contains(box.center));
      });
      if (disagree) {
        conflicts.add(part.id);
        // Only a different number was actually seen at the proposed
        // marker. Do not frame the neighbouring dimension as this pipe.
        if (trace.match(observed[trace.mm] ?? const [], lines: lines) == null) {
          unlocated?.add(part.id);
        }
        break;
      }
    }
  }
  return conflicts;
}

// A complete header dimension can share the outer endpoint of a run.
// Its other witness passes the tee instead of stopping at its centre.
bool _coversRun(IsoDotLine full, IsoDotLine leg) {
  final d = full.b - full.a;
  if (d.distance < .065) return false;
  for (final (base, end) in [(leg.a, leg.b), (leg.b, leg.a)]) {
    if ((base - full.a).distance > .018 && (base - full.b).distance > .018) {
      continue;
    }
    final v = end - full.a;
    final t = (v.dx * d.dx + v.dy * d.dy) / d.distanceSquared;
    if (t > .05 &&
        t < .95 &&
        (full.a + d * t - end).distance < .012 &&
        v.distance > .027 &&
        (full.b - end).distance > .027) {
      return true;
    }
  }
  return false;
}

// Even if OCR missed both neighbouring numbers, a continuous dimension
// crossing a detected tee must not be used for a single leg. Require the
// two shorter spans to meet and a third pipe to leave the shared point.
bool _crossesTee(IsoDotLine full, IsoSheetLines sheet) {
  final runs = sheet.pipes.values.where((p) => _coversRun(full, p)).toList();
  if (runs.length < 2) return false;
  Offset? inside(Offset end, IsoDotLine leg) {
    if ((leg.a - end).distance < .018) return leg.b;
    if ((leg.b - end).distance < .018) return leg.a;
    return null;
  }

  final d = full.b - full.a;
  for (final left in runs) {
    final joint = inside(full.a, left);
    if (joint == null ||
        !runs.any((right) {
          final meet = inside(full.b, right);
          return meet != null && (meet - joint).distance < .018;
        })) {
      continue;
    }
    for (final p in sheet.pipes.values) {
      final far = inside(joint, p);
      if (far == null) continue;
      final ray = far - joint;
      if ((d.dx * ray.dy - d.dy * ray.dx).abs() >
          .15 * d.distance * ray.distance) {
        return true;
      }
    }
  }
  return false;
}

/// Check the topology separately from the written numbers. A centre-to-centre
/// dimension at a tee/elbow must lead to the same junction as its neighbour.
/// Never use pixel distances for a fabrication length or choose a replacement.
Set<String> conflictingIsoJunctions(
  AiScanResult scan,
  IsoLocations observed,
  IsoSheetLines sheet,
) {
  if (sheet.pipes.isEmpty) return {};
  final joins = <String, Map<String, IsoDotLine>>{};
  final nodes = {
    for (final c in scan.components)
      if (c.id.isNotEmpty &&
          const {'elbow45', 'elbow90', 'tee'}.contains(c.type))
        c.id,
  };
  for (final part in scan.segments) {
    if (!_checkablePrint(part)) continue;
    final trace = IsoDimensionTrace.forPart(scan, part.id);
    if (trace == null) continue;
    final mark = trace.match(
      observed[trace.mm] ?? const [],
      lines: sheet.lines,
    );
    if (mark == null) continue;
    final span = isoPrintedSpan(sheet.lines, mark.center);
    final pipe = sheet.pipes[span];
    if (pipe == null) continue;
    for (final (node, ref) in [
      (part.fromId, part.refFrom),
      (part.toId, part.refTo),
    ]) {
      if (node == null || !nodes.contains(node) || ref?.toUpperCase() != 'CL') {
        continue;
      }
      (joins[node] ??= {})[part.id] = pipe;
    }
  }
  final conflicts = <String>{};
  for (final entry in joins.entries) {
    final group = entry.value;
    if (group.length > 3) continue;
    final tee = scan.components
        .where((c) => c.id == entry.key && c.type == 'tee')
        .singleOrNull;
    if (tee != null) {
      // Only flag the encompassing dimension. The two shorter readings
      // still need to agree with one another at the actual junction.
      final totals = group.keys
          .where(
            (id) =>
                _crossesTee(group[id]!, sheet) ||
                group.values.any((leg) => _coversRun(group[id]!, leg)),
          )
          .toList();
      conflicts.addAll(totals);
      for (final id in totals) {
        group.remove(id);
      }
    }
    if (group.length < 2) continue;
    // Do not assume the order of the two marks returned by OCR.
    final first = group.values.first;
    final connected = [first.a, first.b].any(
      (point) => group.values.every(
        (p) => (point - p.a).distance <= .027 || (point - p.b).distance <= .027,
      ),
    );
    if (!connected || group.values.toSet().length != group.length) {
      conflicts.addAll(group.keys);
    }
  }
  return conflicts;
}

bool _checkablePrint(AiSegment part) =>
    part.id.isNotEmpty &&
    !part.userConfirmed &&
    !part.auxiliary &&
    (part.confidence == AiConfidence.high ||
        part.confidence == AiConfidence.medium) &&
    !scanUsesProjection(part) &&
    !scanDimensionMismatch(part) &&
    scanDimensionMm(part) != null;

/// Recover a printed number for review only. A raster is never a scale.
/// Accept a pair of verified witness arms with either a matching mark
/// or two independently located neighbours at the elbows of an offset.
bool _missingPrint(AiSegment s) =>
    s.id.isNotEmpty &&
    !s.auxiliary &&
    !s.userConfirmed &&
    s.dimensionMm == null &&
    (s.rawDimension?.trim().isEmpty ?? true) &&
    s.projections.isEmpty && s.partialProjections.isEmpty;

bool _hasOffsetLegs(AiSegment s) =>
    s.partialProjections.length == 2 || s.partialProjections.length == 3;

bool needsIsoPrintHints(AiScanResult scan) {
  // AiTitleBlock defaults to mm even if the source omitted the unit.
  // Never reinterpret a bare number on an unspecified sheet.
  final result = scan.envelope?['result'];
  final header = result is Map ? result['titleBlock'] : null;
  final units = header is Map ? header['units'] : null;
  return units is String &&
      units.trim().toLowerCase() == 'mm' &&
      scan.titleBlock.units.trim().toLowerCase() == 'mm' &&
      scan.segments.any((s) => _missingPrint(s) ||
          (!s.userConfirmed && !s.auxiliary && _hasOffsetLegs(s) &&
              scanDimensionMm(s) == null));
}

// Both straight cuts and offsets use the same verified elbow neighbours.
// An OCR number is never a route identifier.
class _IsoAnchors {
  final AiScanResult scan;
  final IsoSheetLines sheet;
  final IsoLocations clear;
  late final parts = scan.segments.where((s) => !s.auxiliary).toList();
  final marks = <String, IsoMark>{};
  final reserved = <IsoDotLine, Set<String>>{};
  bool near(Offset a, Offset b) => (a - b).distance <= .027;
  bool fits(IsoMark mark, IsoDotLine line) =>
      near(mark.a, line.a) && near(mark.b, line.b) ||
      near(mark.b, line.a) && near(mark.a, line.b);
  _IsoAnchors(this.scan, this.sheet, this.clear, List<Map> rows) {
    for (final row in rows) {
      final mark = readIsoMark(scan.envelope, row);
      if (mark == null) continue;
      final id = row['id']?.toString() ?? '';
      marks[id] = mark;
      final labelled = isoPrintedSpan(sheet.lines, mark.label);
      for (final line in sheet.lines) {
        if (fits(mark, line) ||
            fits(mark, sheet.pipes[line] ?? line) ||
            labelled == line) {
          (reserved[line] ??= {}).add(id);
        }
      }
    }
  }
  late final conflicts = scan.printConflicts;
  IsoDotLine? neighbour(AiSegment part, String? node, String? ref) =>
      verifiedNeighbour(part, node, ref)?.pipe;

  ({IsoDotLine pipe, AiSegment peer})? verifiedNeighbour(
      AiSegment part, String? node, String? ref) {
    if (node == null || ref != 'CL') return null;
    final fitting = scan.components.where((c) => c.id == node).singleOrNull;
    if (fitting == null ||
        (fitting.type != 'elbow45' && fitting.type != 'elbow90')) {
      return null;
    }
    final peer = parts
        .where((s) => s != part && (s.fromId == node || s.toId == node))
        .singleOrNull;
    return peer == null ? null : _verifiedPeer(peer, node);
  }

  ({IsoDotLine pipe, AiSegment peer})? _verifiedPeer(
    AiSegment peer,
    String node,
  ) {
    if (conflicts.contains(peer.id) ||
        (peer.fromId == node ? peer.refFrom : peer.refTo) != 'CL') {
      return null;
    }
    final trace = IsoDimensionTrace.forPart(scan, peer.id);
    if (trace == null) return null;
    final box = trace.match(clear[trace.mm] ?? const [], lines: sheet.lines);
    if (box == null) return null;
    final line = isoPrintedSpan(sheet.lines, box.center);
    if (line == null || reserved[line]?.singleOrNull != peer.id) return null;
    final pipe = sheet.pipes[line];
    return pipe == null ? null : (pipe: pipe, peer: peer);
  }

  /// A tee supplies two independent neighbours at one centre. Require
  /// both OCR labels and an explicit port assignment for an unmarked leg.
  List<({AiComponent tee, Map<String, IsoDotLine> peers})> teeEnds(
    AiSegment part,
  ) {
    final result = <({AiComponent tee, Map<String, IsoDotLine> peers})>[];
    for (final (node, ref) in [
      (part.fromId, part.refFrom),
      (part.toId, part.refTo),
    ]) {
      if (node == null || ref != 'CL') continue;
      final tee = scan.components
          .where((c) => c.id == node && c.type == 'tee')
          .singleOrNull;
      if (tee == null) continue;
      final peers = <String, IsoDotLine>{};
      final arms = parts
          .where((s) => s.fromId == node || s.toId == node)
          .toList();
      if (arms.length == 3 && arms.map((s) => s.id).toSet().length == 3) {
        for (final arm in arms.where((s) => s != part)) {
          final peer = _verifiedPeer(arm, node);
          if (peer != null) peers[arm.id] = peer.pipe;
        }
      }
      result.add((tee: tee, peers: peers));
    }
    return result;
  }

  Vec3? _outward(AiSegment arm, String node) {
    final v = directionVector(arm.direction);
    return arm.fromId == node || v == null ? v : -v;
  }

  // A conflict blocks the value across the entire page. Only a verified
  // chain can isolate an independent repetition after the fitter resolves
  // the other print. Never change the global index or use the chosen length
  // as evidence of what is printed on the second pipe.
  bool _separateRepeat(IsoDotLine line, (double, Rect) ink, IsoLocations observed) {
    final (mm, box) = ink;
    final same = observed[mm];
    if (parts.length < 4 || conflicts.isNotEmpty || clear[mm]?.isEmpty != true ||
        same == null || same.length != 2 || !same.contains(box) ||
        !sheet.pipes.containsKey(line) || reserved.containsKey(line)) {
      return false;
    }
    final peer = same.where((area) => area != box).singleOrNull;
    if (peer == null || peer.overlaps(box)) return false;
    final prior = isoPrintedSpan(sheet.lines, peer.center);
    if (prior == null || prior == line || !sheet.pipes.containsKey(prior) ||
        sheet.pipes[line] == sheet.pipes[prior]) {
      return false;
    }
    final owner = parts.where((p) => p.userConfirmed && p.printLink != null &&
        fits(p.printLink!.mark, prior)).singleOrNull;
    if (owner == null || IsoDimensionTrace.forReading(scan, owner) == null) {
      return false;
    }
    final linked = owner.printLink!;
    final readings = [
      for (final entry in observed.entries)
        for (final rect in entry.value)
          if (isoPrintedSpan(sheet.lines, rect.center) == prior)
            (entry.key, rect),
    ];
    final pair = _comparisonAt(prior, readings, observed, clear, sheet.lines, linked.hash);
    return pair != null && pair.chosen(linked.mm) != null &&
        readings.every((r) => r.$2.contains(linked.mark.label));
  }

  IsoDotLine? _confirmedSpan(AiSegment part, IsoLocations observed) {
    // A fitter can select an unread witness, but the typed number
    // provides no evidence. Independently re-detect the same two strokes
    // on the same sheet before using their location to suggest neighbours.
    if (part.manualSpan != null) {
      final saved = IsoUnreadLine.forReading(scan, part)?.location;
      if (saved == null || marks.containsKey(part.id) || conflicts.contains(part.id) ||
          scan.isAnglePrint(part.id) || reserved.containsKey(saved.span) ||
          sheet.pipes[saved.span] != saved.pipe ||
          observed.values.expand((boxes) => boxes).any((box) =>
              isoPrintedSpan(sheet.lines, box.center) == saved.span)) {
        return null;
      }
      return saved.span;
    }
    final link = part.printLink;
    if (link == null) return null;
    // A saved choice can orient this photo, but a typed length, a
    // stale fingerprint or another suggestion cannot. Verify the
    // same two endpoints and the original clear ink on each edit.
    final line = isoPrintedSpan(sheet.lines, link.mark.label);
    if (marks.containsKey(part.id) ||
        conflicts.contains(part.id) ||
        scan.isAnglePrint(part.id) ||
        IsoDimensionTrace.forReading(scan, part) == null ||
        line == null ||
        !sheet.pipes.containsKey(line) ||
        reserved.containsKey(line) ||
        !fits(link.mark, line)) {
      return null;
    }
    final boxes = [
      for (final entry in observed.entries)
        for (final box in entry.value)
          if (isoPrintedSpan(sheet.lines, box.center) == line)
            (entry.key, box),
    ];
    final comparison = _comparisonAt(
      line, boxes, observed, clear, sheet.lines, link.hash,
    );
    if (comparison != null) {
      // A confirmed choice locates this span. The rejected number
      // remains in the photo evidence and can never become a hint.
      if (comparison.chosen(link.mm) == null ||
          !boxes.every((item) => item.$2.contains(link.mark.label))) {
        return null;
      }
    } else if (boxes.length != 1 ||
        boxes.single.$1 != link.mm ||
        (clear[link.mm]?.contains(boxes.single.$2) != true &&
            !_separateRepeat(line, boxes.single, observed)) ||
        !near(boxes.single.$2.center, link.mark.label)) {
      return null;
    }
    return line;
  }

  /// A confirmed span identifies one physical leg, not all other lengths.
  /// Each prior leg needs verified ink or an explicitly marked blank span.
  Map<String, IsoDotLine>? _fixedSpans(
    Set<String> missing,
    IsoLocations observed,
  ) {
    final fixed = <String, IsoDotLine>{};
    for (final p in parts) {
      if (missing.contains(p.id)) continue;
      IsoDotLine? line;
      if (p.printLink != null || p.manualSpan != null) {
        line = _confirmedSpan(p, observed);
      } else {
        final node = p.fromId ?? p.toId;
        if (node == null || scan.isAnglePrint(p.id)) return null;
        final peer = _verifiedPeer(p, node);
        final mark = marks[p.id];
        if (peer == null || mark == null) return null;
        line = isoPrintedSpan(sheet.lines, mark.label);
        if (line == null || !fits(mark, line) || sheet.pipes[line] != peer.pipe) {
          return null;
        }
      }
      if (line == null || fixed.containsValue(line)) return null;
      fixed[p.id] = line;
    }
    return fixed;
  }

  // A three-piece offset and a tee each have one invariant leg. Choosing
  // either outer run resolves the other, choosing the invariant alone
  // leaves the ends interchangeable, even with two different numbers.
  Map<String, IsoDotLine> _threeSpans(
    Set<String> missing,
    IsoLocations observed,
  ) {
    if (parts.length != 3 || missing.isEmpty) return const {};
    final role = uniqueRole();
    if (role == null) return const {};
    final fixed = _fixedSpans(missing, observed);
    if (fixed == null || fixed.isEmpty) return const {};
    final lines = sheet.pipes.keys.where(
      (l) => scan.components.length != 1 || !_crossesTee(sheet.pipes[l]!, sheet),
    ).toSet();
    if (lines.length != 3 || !lines.containsAll(fixed.values)) return const {};
    for (final e in fixed.entries) {
      if ((e.key == role.id) != (e.value == role.line)) return const {};
    }
    lines.removeAll([...fixed.values, role.line]);
    return {
      for (final id in missing)
        if (id == role.id && !reserved.containsKey(role.line))
          id: role.line
        else if (id != role.id &&
            lines.length == 1 &&
            !reserved.containsKey(lines.single))
          id: lines.single,
    };
  }

  /// Match a whole unbranched route to the thick strokes, starting at an
  /// identified open end. Numbers never supply topology. Each suggested
  /// length must independently pass the normal OCR and ambiguity checks.
  Map<String, IsoDotLine> _chain(
    Set<String> missing,
    IsoLocations observed, {
    (String, IsoDotLine)? trialEnd,
  }) {
    final count = parts.length;
    final fittings = {for (final c in scan.components) c.id: c};
    if (count < 4 ||
        count > 64 ||
        sheet.pipes.length != count ||
        missing.isEmpty ||
        missing.length == count ||
        parts.map((p) => p.id).toSet().length != count ||
        scan.components.length != count - 1 ||
        fittings.length != count - 1 ||
        fittings.keys.contains('') ||
        fittings.values.any(
          (f) =>
              f.confidence == AiConfidence.low ||
              f.confidence == AiConfidence.unknown ||
              !const {'elbow45', 'elbow90', 'reducer'}.contains(f.type),
        ) ||
        fittings.values.where((f) => f.type == 'reducer').length > 1) {
      return const {};
    }
    final ends = <AiSegment>[];
    final joints = <String, List<AiSegment>>{};
    final pinned = <String, IsoDotLine>{};
    var corroborated = false;
    for (final part in parts) {
      if (part.fromId == part.toId ||
          part.id.isEmpty ||
          directionVector(part.direction) == null) {
        return const {};
      }
      for (final (node, ref) in [
        (part.fromId, part.refFrom),
        (part.toId, part.refTo),
      ]) {
        if (node == null) {
          if (ref != 'EOP') return const {};
          ends.add(part);
        } else {
          final fitting = fittings[node];
          if (fitting == null ||
              ref != (fitting.type == 'reducer' ? 'FACE' : 'CL')) {
            return const {};
          }
          (joints[node] ??= []).add(part);
        }
      }
      if (missing.contains(part.id)) continue;
      if (trialEnd != null && trialEnd.$1 == part.id) {
        // Used only to narrow the interactive picker. Neither end is
        // assigned until the fitter selects, checks and saves its span.
        if (!sheet.pipes.containsKey(trialEnd.$2)) return const {};
        pinned[part.id] = trialEnd.$2;
        corroborated = true;
        continue;
      }
      if (part.printLink != null || part.manualSpan != null) {
        final line = _confirmedSpan(part, observed);
        if (line == null || pinned.containsValue(line)) return const {};
        pinned[part.id] = line;
        corroborated = true;
        continue;
      }
      final mark = marks[part.id];
      final trace = IsoDimensionTrace.forPart(scan, part.id);
      if (mark == null ||
          trace == null ||
          scan.isAnglePrint(part.id) ||
          scan.sharedPrints.contains(part.id)) {
        return const {};
      }
      final line = isoPrintedSpan(sheet.lines, mark.label);
      if (line == null ||
          !sheet.pipes.containsKey(line) ||
          reserved[line]?.singleOrNull != part.id ||
          !fits(mark, line) ||
          pinned.containsValue(line)) {
        return const {};
      }
      // A disputed value stays disputed. Only its physical location
      // can orient a route if OCR also saw the stated number here.
      final box = trace.match(
        observed[trace.mm] ?? const [],
        lines: sheet.lines,
      );
      if (box != null && isoPrintedSpan(sheet.lines, box.center) == line) {
        corroborated = true;
      } else if (box != null || conflicts.contains(part.id)) {
        return const {};
      }
      pinned[part.id] = line;
    }
    if (!corroborated ||
        ends.length != 2 ||
        joints.length != count - 1 ||
        joints.values.any((runs) => runs.length != 2)) {
      return const {};
    }
    final starts = ends.where((p) => pinned.containsKey(p.id)).toList();
    if (starts.isEmpty) return const {};
    // The gap at a concentric reducer leaves two apparent extra ends.
    // A single saved photo selection may locate the opposite terminal
    // for review, never the interior lengths. Model-only anchors still
    // require two ends. A picker trial does not confirm any length.
    final needsEnd = starts.length == 1 &&
        fittings.values.any((c) => c.type == 'reducer');
    if (needsEnd && trialEnd == null &&
        (missing.length != count - 1 ||
            !starts.single.userConfirmed ||
            starts.single.printLink == null && starts.single.manualSpan == null)) {
      return const {};
    }
    final ordered = [starts.first];
    final headings = <Vec3>[];
    final turns = <String>[];
    String? prior;
    while (ordered.length < count) {
      final current = ordered.last;
      final node = current.fromId == prior ? current.toId : current.fromId;
      if (node == null) return const {};
      final next = joints[node]!.singleWhere((r) => r != current);
      if (ordered.contains(next)) return const {};
      final u = _outward(current, node)!, v = _outward(next, node)!;
      if (headings.isEmpty) headings.add(-u);
      headings.add(v);
      final fit = fittings[node]!;
      final cos = switch (fit.type) {
        'elbow45' => math.sqrt1_2,
        'reducer' => 1.0,
        _ => 0.0,
      };
      if ((u.dot(v) + cos).abs() > .06) return const {};
      if (fit.type == 'reducer') {
        final (large, small) = scanComponentSizes(fit, scan.sizeNotation);
        final sizes = {current.dn, next.dn};
        if (large == null ||
            small == null ||
            large <= small ||
            !sizes.containsAll([large, small]) ||
            RegExp(
              r'\bECC\w*',
              caseSensitive: false,
            ).hasMatch(fit.label ?? '') ||
            u.dot(v) > -.999 ||
            fit.endType != 'BW' ||
            !RegExp(
              r'\bCON(?:C|CENTRIC)?\b',
              caseSensitive: false,
            ).hasMatch(fit.label ?? '')) {
          return const {};
        }
      } else if (current.dn != null &&
          next.dn != null &&
          current.dn != next.dn) {
        return const {};
      }
      turns.add(fit.type);
      ordered.add(next);
      prior = node;
    }
    final start = pinned[ordered.first.id]!;
    final initial = sheet.pipes[start]!;
    final assigned = <String, IsoDotLine>{ordered.first.id: start};
    final free = {...sheet.pipes}..remove(start);
    // Either end of the printed span may be written first.
    bool hasNeighbour(Offset point) =>
        free.values.any((p) => touches(p, point));
    final joint = [initial.a, initial.b].where(hasNeighbour).singleOrNull;
    if (joint == null) return const {};
    var incoming = joint == initial.a
        ? initial.a - initial.b
        : initial.b - initial.a;
    final drawn = [incoming];
    var at = joint;
    for (int i = 1; i < count; i++) {
      final reduce = turns[i - 1] == 'reducer';
      if (reduce && hasNeighbour(at)) return const {};
      final matches = <(IsoDotLine, Offset, Offset)>[];
      for (final entry in free.entries) {
        final pipe = entry.value;
        for (final (a, b) in [(pipe.a, pipe.b), (pipe.b, pipe.a)]) {
          if (reduce) {
            final gap = a - at, next = b - a;
            bool follows(Offset d) =>
                d.distance > 0 &&
                incoming.dx * d.dx + incoming.dy * d.dy >
                    .995 * incoming.distance * d.distance;
            if (gap.distance <= .027 || !follows(gap) || !follows(next)) {
              continue;
            }
          } else if (!near(at, a)) {
            continue;
          }
          matches.add((entry.key, a, b));
        }
      }
      if (matches.length != 1) return const {};
      final (line, a, b) = matches.single;
      final id = ordered[i].id;
      if ((pinned.containsKey(id) && pinned[id] != line) ||
          (missing.contains(id) && reserved.containsKey(line))) {
        return const {};
      }
      final delta = b - a;
      if (!reduce &&
          (incoming.dx * delta.dy - incoming.dy * delta.dx).abs() <=
              .15 * incoming.distance * delta.distance) {
        return const {};
      }
      free.remove(line);
      if (hasNeighbour(a)) return const {};
      // Parallel runs in the model must still point the same way
      // (or opposite ways) in the projection, even on a tilted photo.
      for (int j = 0; j < i; j++) {
        final cos = headings[i].dot(headings[j]);
        if (cos.abs() < .9999) continue;
        final d = drawn[j];
        if ((d.dx * delta.dx + d.dy * delta.dy) * cos.sign <
            .985 * d.distance * delta.distance) {
          return const {};
        }
      }
      drawn.add(delta);
      assigned[id] = line;
      at = b;
      incoming = delta;
    }
    // A non-adjacent contact would imply a branch or loop.
    final runs = assigned.values.map((l) => sheet.pipes[l]!).toList();
    for (int i = 0; i < runs.length; i++) {
      for (int j = i + 2; j < runs.length; j++) {
        if (touches(runs[i], runs[j].a) || touches(runs[i], runs[j].b)) {
          return const {};
        }
      }
    }
    if (needsEnd && trialEnd == null) {
      final last = ordered.last.id;
      return {last: assigned[last]!};
    }
    return {
      for (final e in assigned.entries)
        if (missing.contains(e.key)) e.key: e.value,
    };
  }

  /// Validate both elbow angles in model space. On the sheet we can check
  /// incidence and parallelism, but angles change under projection.
  AiSegment? _offsetMiddle() {
    if (parts.length != 3 ||
        parts.map((p) => p.id).toSet().length != 3 ||
        parts.map((p) => p.dn).whereType<int>().toSet().length > 1) {
      return null;
    }
    final mid = parts
        .where((p) => p.fromId != null && p.toId != null)
        .singleOrNull;
    if (mid == null ||
        mid.fromId == mid.toId ||
        mid.refFrom != 'CL' ||
        mid.refTo != 'CL') {
      return null;
    }
    final ends = parts.where((p) => p != mid);
    if (ends.length != 2) return null;
    final start = ends.first, target = ends.last;
    String? elbow(AiSegment p) {
      if (p.fromId == null && p.refFrom == 'EOP' && p.refTo == 'CL') {
        return p.toId;
      }
      if (p.toId == null && p.refTo == 'EOP' && p.refFrom == 'CL') {
        return p.fromId;
      }
      return null;
    }

    final first = elbow(start), last = elbow(target);
    if (first == null ||
        last == null ||
        !{first, last}.containsAll([mid.fromId, mid.toId])) {
      return null;
    }
    final fitting = scan.components.where((c) => c.id == first).singleOrNull;
    final other = scan.components.where((c) => c.id == last).singleOrNull;
    if (fitting == null ||
        other?.type != fitting.type ||
        !const {'elbow45', 'elbow90'}.contains(fitting.type)) {
      return null;
    }
    final u = _outward(start, first),
        v = _outward(target, last),
        w = _outward(mid, first);
    final cosine = fitting.type == 'elbow45' ? math.sqrt1_2 : 0.0;
    if (u == null ||
        v == null ||
        w == null ||
        u.dot(v) > -.985 ||
        (u.dot(w) + cosine).abs() > .06 ||
        (v.dot(w) - cosine).abs() > .06) {
      return null;
    }

    return mid;
  }

  /// In a three-pipe drawing, reversing the run swaps the two open ends
  /// but cannot change the central span or the branch of a tee. Identify
  /// only that invariant span. Do not use page order or printed lengths.
  ({String id, IsoDotLine line})? uniqueRole() {
    if (parts.length != 3 ||
        parts.map((p) => p.id).toSet().length != 3 ||
        sheet.pipes.length < 3 ||
        sheet.pipes.length > 4) {
      return null;
    }
    final lines = sheet.pipes.keys.toList();
    if (scan.components.length == 1) {
      final tee = scan.components.single;
      final branch = tee.branchId;
      final byId = {for (final arm in parts) arm.id: arm};
      if (tee.type != 'tee' ||
          branch == null ||
          tee.runIds.length != 2 ||
          {...tee.runIds, branch}.length != 3 ||
          !byId.keys.toSet().containsAll([...tee.runIds, branch]) ||
          parts.any(
            (p) =>
                !(p.fromId == tee.id &&
                        p.refFrom == 'CL' &&
                        p.toId == null &&
                        p.refTo == 'EOP' ||
                    p.toId == tee.id &&
                        p.refTo == 'CL' &&
                        p.fromId == null &&
                        p.refFrom == 'EOP'),
          )) {
        return null;
      }
      final first = byId[tee.runIds.first]!, last = byId[tee.runIds.last]!;
      final u = _outward(first, tee.id),
          v = _outward(last, tee.id),
          w = _outward(byId[branch]!, tee.id);
      if (u == null ||
          v == null ||
          w == null ||
          u.dot(v) > -.985 ||
          u.dot(w).abs() > .1 ||
          v.dot(w).abs() > .1 ||
          first.dn != null && last.dn != null && first.dn != last.dn) {
        return null;
      }
      lines.removeWhere((line) => _crossesTee(sheet.pipes[line]!, sheet));
      if (lines.length != 3) return null;
      final tap = lines.where((line) {
        final mains = lines.where((l) => l != line);
        final l = mains.first, r = mains.last;
        if (!shareIsoChainDot(
          (a: l.a, b: l.b, label: (l.a + l.b) / 2),
          (a: r.a, b: r.b, label: (r.a + r.b) / 2),
        )) {
          return false;
        }
        final a = sheet.pipes[l]!, b = sheet.pipes[r]!;
        final join = [a.a, a.b].where((end) => touches(b, end)).singleOrNull;
        if (join == null ||
            !near(near(join, a.a) ? l.a : l.b, near(join, b.a) ? r.a : r.b)) {
          return false;
        }
        return fitsTee(
          tee,
          {first.id: a, last.id: b},
          branch,
          sheet.pipes[line]!,
        );
      }).singleOrNull;
      return tap == null ? null : (id: branch, line: tap);
    }
    if (scan.components.length != 2 || lines.length != 3) return null;
    final mid = _offsetMiddle();
    if (mid == null) return null;
    final bend = lines.where((line) {
      final centre = sheet.pipes[line]!;
      // Exactly one different leg at each joint, and no loop at the tips.
      Offset? tip(Offset joint, Offset opposite) {
        final outer = lines
            .where((l) => l != line && touches(sheet.pipes[l]!, joint))
            .singleOrNull;
        if (outer == null) return null;
        final pipe = sheet.pipes[outer]!;
        if (touches(pipe, opposite)) return null;
        return [pipe.a, pipe.b].where((p) => !near(p, joint)).singleOrNull;
      }

      final first = tip(centre.a, centre.b), last = tip(centre.b, centre.a);
      if (first == null || last == null || near(first, last)) return false;
      return _parallelEnds(
        centre.a - first,
        centre.b - centre.a,
        last - centre.b,
      );
    }).singleOrNull;
    return bend == null ? null : (id: mid.id, line: bend);
  }

  bool _parallelEnds(Offset a, Offset b, Offset c) =>
      a.distance > 0 &&
      b.distance > 0 &&
      c.distance > 0 &&
      (a.dx * b.dy - a.dy * b.dx).abs() > .15 * a.distance * b.distance &&
      a.dx * c.dx + a.dy * c.dy >= .985 * a.distance * c.distance;

  /// Follow an offset from a verified open end. The middle alone cannot
  /// distinguish two parallel end runs, even if the labels happen to match.
  Map<String, IsoDotLine>? offsetEnds(Set<String> eligible) {
    if (eligible.isEmpty) return null;
    final mid = _offsetMiddle();
    if (mid == null) return null;
    final ends = parts.where((p) => p != mid);
    final target = ends.where((p) => eligible.contains(p.id)).singleOrNull;
    if (target == null) return null;
    final start = ends.singleWhere((p) => p != target);
    final first = (start.fromId ?? start.toId)!;
    final known = _verifiedPeer(start, first)?.pipe;
    if (known == null || !_matchesMark(start, known)) return null;
    final missingMiddle = eligible.contains(mid.id);
    // Each joint must have just one continuation. Even an unlabelled
    // extra witness is a reason to stop before using the OCR numbers.
    final bend = sheet.pipes.entries
        .where(
          (e) =>
              e.value != known &&
              (touches(known, e.value.a) || touches(known, e.value.b)),
        )
        .singleOrNull;
    if (bend == null) return null;
    if (missingMiddle) {
      if (reserved.containsKey(bend.key)) return null;
    } else if (_verifiedPeer(mid, first)?.pipe != bend.value ||
        !_matchesMark(mid, bend.value)) {
      return null;
    }
    final centre = bend.value;
    final joint = [
      centre.a,
      centre.b,
    ].where((p) => touches(known, p)).singleOrNull;
    if (joint == null) return null;
    final exit = centre.a == joint ? centre.b : centre.a;
    final end = sheet.pipes.entries
        .where((e) => e.key != bend.key && touches(e.value, exit))
        .singleOrNull;
    if (end == null || reserved.containsKey(end.key)) return null;
    final pipe = end.value;
    final tip = [pipe.a, pipe.b].where((p) => !near(p, exit)).singleOrNull;
    if (tip == null ||
        sheet.pipes.entries.any(
          (e) => e.key != end.key && touches(e.value, tip),
        )) {
      return null;
    }
    final away = known.a - known.b;
    final a = away * (near(known.a, joint) ? 1.0 : -1.0);
    final b = exit - joint, c = tip - exit;
    if (!_parallelEnds(a,b,c)) return null;
    return {target.id: end.key, if (missingMiddle) mid.id: bend.key};
  }

  bool _matchesMark(AiSegment part, IsoDotLine pipe) {
    final mark = marks[part.id];
    final line = sheet.pipes.keys
        .where((l) => sheet.pipes[l] == pipe)
        .singleOrNull;
    return mark != null &&
        line != null &&
        (fits(mark, line) || fits(mark, pipe));
  }

  /// One identified main arm plus the shared chain dot can locate a pair
  /// of missing dimensions. With only a known branch the two main arms
  /// are interchangeable. Do not select one by page or model order.
  Iterable<Map<String, IsoDotLine>> teePairs(Set<String> eligible) sync* {
    if (eligible.length < 2) return;
    for (final tee in scan.components.where((c) => c.type == 'tee')) {
      final branchId = tee.branchId;
      if (branchId == null ||
          !eligible.contains(branchId) ||
          tee.runIds.length != 2 ||
          tee.runIds.toSet().length != 2 ||
          tee.runIds.contains(branchId) ||
          tee.id.isEmpty ||
          scan.components.where((c) => c.id == tee.id).length != 1) {
        continue;
      }
      final missing = tee.runIds.where(eligible.contains).singleOrNull;
      if (missing == null) continue;
      final known = tee.runIds.firstWhere((id) => id != missing);
      final arms = parts
          .where((s) => s.fromId == tee.id || s.toId == tee.id)
          .toList();
      final byId = {for (final arm in arms) arm.id: arm};
      if (arms.length != 3 ||
          !byId.keys.toSet().containsAll([known, missing, branchId]) ||
          arms.any(
            (arm) =>
                arm.fromId == arm.toId ||
                (arm.fromId == tee.id ? arm.refFrom : arm.refTo) != 'CL',
          )) {
        continue;
      }
      final peer = _verifiedPeer(byId[known]!, tee.id);
      if (peer == null) continue;
      final marked = marks[known];
      final mainLine = sheet.pipes.keys
          .where((line) => sheet.pipes[line] == peer.pipe)
          .singleOrNull;
      if (marked == null ||
          mainLine == null ||
          !(fits(marked, mainLine) || fits(marked, peer.pipe))) {
        continue;
      }
      final u = _outward(byId[known]!, tee.id);
      final v = _outward(byId[missing]!, tee.id);
      final w = _outward(byId[branchId]!, tee.id);
      if ((u != null && v != null && u.dot(v) > -.985) ||
          (w != null &&
              (u != null && u.dot(w).abs() > .1 ||
                  v != null && v.dot(w).abs() > .1))) {
        continue;
      }
      // Only a single fork extending this exact dimension chain qualifies.
      // Consider competing geometry even when one label is illegible.
      final solutions = <Map<String, IsoDotLine>>[];
      final incident = sheet.pipes.entries
          .where(
            (e) =>
                e.key != mainLine &&
                (touches(peer.pipe, e.value.a) ||
                    touches(peer.pipe, e.value.b)),
          )
          .toList();
      if (incident.length > 16) continue;
      for (final run in incident) {
        final line = run.key;
        if (!shareIsoChainDot(
          (a: mainLine.a, b: mainLine.b, label: marked.label),
          (a: line.a, b: line.b, label: (line.a + line.b) / 2),
        )) {
          continue;
        }
        final leg = run.value;
        final join = [
          leg.a,
          leg.b,
        ].where((end) => touches(peer.pipe, end)).singleOrNull;
        if (join == null) continue;
        final dot = [
          line.a,
          line.b,
        ].where((p) => touches(mainLine, p)).singleOrNull;
        if (dot == null ||
            !near(join, dot == line.a ? leg.a : leg.b) ||
            !near(join, near(dot, mainLine.a) ? peer.pipe.a : peer.pipe.b)) {
          continue;
        }
        for (final tap in incident) {
          if (tap.key == line || !touches(tap.value, join)) continue;
          if (!fitsTee(
                tee,
                {known: peer.pipe, missing: leg},
                branchId,
                tap.value,
              ) ||
              !fitsTee(
                tee,
                {known: peer.pipe, branchId: tap.value},
                missing,
                leg,
              )) {
            continue;
          }
          solutions.add({missing: line, branchId: tap.key});
        }
      }
      final pair = solutions.singleOrNull;
      if (pair == null || pair.values.any(reserved.containsKey)) continue;
      // The arms may also touch an elbow. Respect its independent evidence.
      if (pair.entries.every((e) {
        final arm = byId[e.key]!;
        return connects(
          sheet.pipes[e.value]!,
          neighbour(arm, arm.fromId, arm.refFrom),
          neighbour(arm, arm.toId, arm.refTo),
        );
      })) {
        yield pair;
      }
    }
  }

  final _totals = <IsoDotLine, bool>{};

  bool fitsTee(
    AiComponent tee,
    Map<String, IsoDotLine> peers,
    String id,
    IsoDotLine pipe,
  ) {
    if (peers.values.any((p) => _coversRun(pipe, p) || _coversRun(p, pipe))) {
      return false;
    }
    if (_totals.putIfAbsent(pipe, () => _crossesTee(pipe, sheet))) return false;
    final all = {...peers, id: pipe};
    final centres = [
      pipe.a,
      pipe.b,
    ].where((c) => peers.values.every((p) => touches(p, c)));
    if (peers.isEmpty) return true;
    final centre = centres.singleOrNull;
    if (centre == null) return false;
    if (peers.length < 2 || tee.runIds.length != 2 || tee.branchId == null) {
      return true;
    }
    final main = tee.runIds.toSet();
    if (main.length != 2 ||
        main.contains(tee.branchId) ||
        !all.keys.toSet().containsAll({...main, tee.branchId!})) {
      return false;
    }
    Offset ray(String key) {
      final line = all[key]!;
      final delta = line.b - line.a;
      return delta * (near(line.a, centre) ? 1.0 : -1.0) / delta.distance;
    }

    final u = ray(main.first), v = ray(main.last), branch = ray(tee.branchId!);
    // Opposite straight arms remain collinear under perspective.
    // The branch need not be perpendicular on the printed page.
    return u.dx * v.dx + u.dy * v.dy < -.985 &&
        (u.dx * branch.dy - u.dy * branch.dx).abs() > .15;
  }

  bool touches(IsoDotLine line, Offset v) => near(line.a, v) || near(line.b, v);

  bool connects(IsoDotLine pipe, IsoDotLine? left, IsoDotLine? right) {
    if (pipe == left || pipe == right) return false;
    bool aligned(Offset a, Offset b) =>
        (left == null || touches(left, a)) &&
        (right == null || touches(right, b));
    return aligned(pipe.a, pipe.b) || aligned(pipe.b, pipe.a);
  }
}

Map<String, IsoDimensionTrace> missingIsoPrintHints(
  AiScanResult scan,
  IsoLocations observed,
  IsoLocations clear,
  IsoSheetLines sheet, {
  List<Rect> angles = const [],
  Map<String, IsoDimensionTrace>? disputes,
  Map<String, IsoUnreadLine>? unread,
  Map<String, IsoPendingPrint>? waitingFor,
  IsoOutletOrigin? outlet,
}) {
  final hash = scan.sourceHash;
  final result = scan.envelope?['result'];
  if (!needsIsoPrintHints(scan) ||
      hash == null ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
      result is! Map ||
      result['segments'] is! List ||
      sheet.pipes.isEmpty) {
    return const {};
  }
  final rows = (result['segments'] as List).whereType<Map>().toList();
  final parts = scan.segments.where((s) => !s.auxiliary).toList();
  final anchor = _IsoAnchors(scan,sheet,clear,rows);
  final linked = parts.any((p) => p.printLink != null || p.manualSpan != null);
  if (linked) {
    for (final part in parts) {
      final raw = rows.where((r) => r['id'] == part.id).singleOrNull;
      if (raw == null ||
          raw['fromId'] != part.fromId ||
          raw['toId'] != part.toId ||
          raw['refFrom'] != part.refFrom ||
          raw['refTo'] != part.refTo ||
          (part.manualSpan != null &&
              (raw['dimensionLine'] != null || raw['dimensionMm'] != null ||
                  raw['rawDimension'] != null || (part.slope ?? '').trim().isNotEmpty ||
                  angles.any((r) => isoPrintedSpan(sheet.lines, r.center) == part.manualSpan!.span))) ||
          (part.printLink != null &&
              (raw['dimensionLine'] != null ||
                  raw['dimensionMm'] != null ||
                  angles.any((r) => anchor.near(r.center, part.printLink!.mark.label))))) {
        return const {};
      }
    }
  }
  final conflicts = scan.printConflicts;
  final claims = <IsoDotLine, List<String>>{};
  final unmarked = <String>{};
  for (final part in parts.where(_missingPrint)) {
    final id = part.id;
    if (conflicts.contains(id) ||
        scan.printUnlocated(id) ||
        scan.isAnglePrint(id) ||
        parts.where((s) => s.id == id).length != 1) {
      continue;
    }
    final row = rows.where((r) => r['id'] == id).singleOrNull;
    if (row == null) continue;
    final mark = anchor.marks[id];
    if (mark == null && row['dimensionLine'] != null) continue;
    if (mark == null) unmarked.add(id);
    if (linked) continue;
    final left = anchor.neighbour(part, part.fromId, part.refFrom);
    final right = anchor.neighbour(part, part.toId, part.refTo);
    final tees = anchor.teeEnds(part);
    final anchored = tees.any(
      (t) =>
          t.peers.length == 2 &&
          t.tee.runIds.length == 2 &&
          t.tee.branchId != null,
    );
    if (mark == null &&
        !anchored &&
        (left == null || right == null || left == right)) {
      continue;
    }
    final labelled = mark == null
        ? null
        : isoPrintedSpan(sheet.lines, mark.label);
    final span = sheet.pipes.keys.where((line) {
      final pipe = sheet.pipes[line]!;
      if (mark != null &&
          (!anchor.fits(mark, line) && !anchor.fits(mark, pipe) ||
              labelled != line)) {
        return false;
      }
      return anchor.connects(pipe, left, right) &&
          tees.every((t) => anchor.fitsTee(t.tee, t.peers, id, pipe));
    }).singleOrNull;
    if (span == null ||
        anchor.reserved[span]?.any((other) => other != id) == true) {
      continue;
    }
    (claims[span] ??= []).add(id);
  }
  // A partial response may contain high-confidence lengths but no
  // coordinates. Reuse the same complete placement as the photo viewer,
  // and keep the usual collision, ink and manual-confirmation gates.
  if ((!linked || _offsetWithPrints(scan)) &&
      unmarked.isNotEmpty && parts.any(_checkablePrint)) {
    final located = locateIsoTreePrints(scan, observed, clear, sheet, angles: angles);
    for (final id in unmarked) {
      final match = located[id];
      if (match == null) continue;
      final span = isoPrintedSpan(sheet.lines, match.label);
      if (span == null || anchor.reserved.containsKey(span)) continue;
      final owners = claims[span] ??= [];
      if (!owners.contains(id)) owners.add(id);
    }
  }
  final routed = linked && parts.length == 3
      ? anchor._threeSpans(unmarked, observed)
      : anchor._chain(unmarked, observed);
  final branches = anchor._outletOptions(unmarked, observed, outlet, rows);
  for (final e in branches.entries) {
    final line = e.value.singleOrNull;
    if (line == null) continue;
    final owners = claims[line] ??= [];
    if (!owners.contains(e.key)) owners.add(e.key);
  }
  for (final e in routed.entries) {
    final owners = claims[e.value] ??= [];
    if (!owners.contains(e.key)) owners.add(e.key);
  }
  if (!linked && unmarked.length == 3 && anchor.reserved.isEmpty) {
    final role = anchor.uniqueRole();
    if (role != null && unmarked.contains(role.id)) {
      (claims[role.line] ??= []).add(role.id);
    }
  }
  final pairs = <Map<String, IsoDotLine>>[
    if (!linked) ...[
      ...anchor.teePairs(unmarked),
      if (anchor.offsetEnds(unmarked) case final ends?) ends,
    ],
  ];
  for (final pair in pairs) {
    for (final e in pair.entries) {
      final owners = claims[e.value] ??= [];
      if (!owners.contains(e.key)) owners.add(e.key);
    }
  }
  if (claims.isEmpty) return const {};
  final disputed = angles
      .map((r) => isoPrintedSpan(sheet.lines, r.center))
      .toSet();
  final readings = <IsoDotLine, List<(double, Rect)>>{};
  for (final n in observed.entries) {
    for (final box in n.value) {
      final span = isoPrintedSpan(sheet.lines, box.center);
      if (span != null && claims.containsKey(span)) {
        (readings[span] ??= []).add((n.key, box));
      }
    }
  }
  final hints = <String, IsoDimensionTrace>{};
  final repeated = <String>{};
  final assigned = <String>{};
  for (final id in claims.values.expand((ids) => ids)) {
    if (!assigned.add(id)) repeated.add(id);
  }
  for (final entry in claims.entries) {
    final id = entry.value.singleOrNull;
    if (id == null || repeated.contains(id)) continue;
    final line = entry.key;
    if (disputed.contains(line)) continue;
    final readingsHere = readings[line];
    // A complete walk can locate a blank without estimating its length.
    // At a free end require a saved choice at the other terminal as
    // well. _chain has rechecked its line, pipe and photo evidence.
    if (unread != null && readingsHere == null && routed[id] == line &&
        parts.length >= 4 && !scan.isError && conflicts.isEmpty) {
      final part = parts.singleWhere((s) => s.id == id);
      final raw = rows.where((r) => r['id'] == id).singleOrNull;
      final pipe = sheet.pipes[line];
      final inside = part.fromId != null && part.toId != null;
      final located = inside || parts.any((end) =>
          end.id != id &&
          (end.fromId == null || end.toId == null) &&
          end.userConfirmed &&
          (end.manualSpan != null || end.printLink != null));
      if (located && pipe != null && raw != null &&
          raw['dimensionLine'] == null && raw['dimensionMm'] == null &&
          raw['rawDimension'] == null &&
          raw['fromId'] == part.fromId && raw['toId'] == part.toId &&
          raw['refFrom'] == part.refFrom && raw['refTo'] == part.refTo &&
          (part.slope ?? '').trim().isEmpty &&
          !sheet.pipes.values.any((other) => _coversRun(pipe, other))) {
        unread[id] = IsoUnreadLine._(IsoManualSpan(hash, line, pipe));
      }
      continue;
    }
    // Two mutually overlapping readings can guide a manual comparison.
    // Keep them OUT of the hints and out of the manufacturing values.
    if (linked && disputes != null && readingsHere?.length == 2) {
      final trace = _comparisonAt(
        line, readingsHere!, observed, clear, sheet.lines, hash,
      );
      if (trace != null) disputes[id] = trace;
      continue;
    }
    final ink = readingsHere?.singleOrNull;
    if (ink == null || !ink.$1.isFinite || ink.$1 <= 0) continue;
    if (clear[ink.$1]?.contains(ink.$2) == true) {
      hints[id] = IsoDimensionTrace(line.a, line.b, ink.$2.center, ink.$1, hash);
    } else if (linked && routed[id] == line &&
        anchor._separateRepeat(line, ink, observed)) {
      hints[id] = _RepeatedPrint(line, ink.$2, ink.$1, hash);
    }
  }
  // A repeated print can be visible but held back by a dispute on a
  // different pipe. Only name the prerequisite, never propose a length.
  if (waitingFor != null && disputes != null && linked &&
      parts.length >= 4 && conflicts.isEmpty) {
    for (final entry in routed.entries) {
      final id = entry.key, line = entry.value;
      if (hints.containsKey(id) || claims[line]?.singleOrNull != id ||
          repeated.contains(id) || disputed.contains(line)) {
        continue;
      }
      final ink = readings[line]?.singleOrNull;
      if (ink == null || clear[ink.$1]?.isEmpty != true) continue;
      final same = observed[ink.$1];
      if (same == null || same.length != 2) continue;
      final peer = same.where((r) => r != ink.$2).singleOrNull;
      if (peer == null || peer.overlaps(ink.$2)) continue;
      final otherLine = isoPrintedSpan(sheet.lines, peer.center);
      final other = claims[otherLine]?.singleOrNull;
      final pair = disputes[other];
      if (other != null && other != id && routed[other] == otherLine &&
          pair is IsoReadingPair && pair.chosen(ink.$1) != null &&
          peer.contains(pair.label)) {
        waitingFor[id] = IsoPendingPrint._(other, hash, line, ink.$2);
      }
    }
  }
  // Both independent numbers are required. No propagation from another
  // provisional value, or from the difference to an overall dimension.
  for (final pair in pairs) {
    if (!pair.keys.every(hints.containsKey)) {
      for (final id in pair.keys) {
        hints.remove(id);
      }
    }
  }
  return Map.unmodifiable(hints);
}

/// Coordinates below 1000 can also be pixels. Require two independent
/// printed spans, both ends and the exact printed numbers. A plausible
/// normalized mark anywhere on the sheet vetoes the change of units.
AiScanResult verifyIsoMarkUnits(
  AiScanResult scan,
  IsoSheetLines sheet,
  IsoLocations clear,
  IsoLocations observed,
) {
  final env = scan.envelope;
  final result = env?['result'];
  if (env?['isoInputSize'] == null ||
      env?['isoVerifiedPixelMarks'] == true ||
      result is! Map ||
      result['segments'] is! List ||
      sheet.pipes.length < 2 ||
      scan.titleBlock.units != 'mm' ||
      scan.printConflicts.isNotEmpty) {
    return scan;
  }
  final rows = (result['segments'] as List)
      .whereType<Map>()
      .where((s) => s['dimensionLine'] != null)
      .toList();
  if (rows.length < 2 || rows.length > sheet.pipes.length) return scan;
  final pixels = scan.copyWith(verifiedPixelMarks: true);
  final anchor = _IsoAnchors(pixels, sheet, clear, rows);
  final used = <IsoDotLine>{};
  for (final row in rows) {
    final id = row['id'];
    final original = readIsoMark(env, row);
    if (original != null &&
        (isoPrintedSpan(sheet.lines, original.label) != null ||
            sheet.pipes.entries.any(
              (e) =>
                  anchor.fits(original, e.key) ||
                  anchor.fits(original, e.value),
            ))) {
      return scan;
    }
    final part = scan.segments.where((s) => s.id == id).singleOrNull;
    final mark = anchor.marks[id];
    if (part == null || mark == null || !_checkablePrint(part)) return scan;
    final line = isoPrintedSpan(sheet.lines, mark.label);
    if (line == null ||
        !sheet.pipes.containsKey(line) ||
        !anchor.fits(mark, line) ||
        !used.add(line)) {
      return scan;
    }
    final ink = observed.entries
        .expand((e) => e.value.map((r) => (e.key, r)))
        .where((pair) => isoPrintedSpan(sheet.lines, pair.$2.center) == line)
        .singleOrNull;
    if (ink == null ||
        ink.$1 != scanDimensionMm(part) ||
        clear[ink.$1]?.contains(ink.$2) != true) {
      return scan;
    }
  }
  return pixels;
}

// Recheck the geometry only. Do not retry OCR or modify the source scan.
Future<_IsoInk?> _upgradeIsoInk(
    Uint8List bytes, String hash, _IsoInk old) async {
  if (bytes.isEmpty) return null;
  try {
    if (await compute(_photoDigest, bytes) != hash) return null;
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final codec = await ui.instantiateImageCodecWithSize(buffer,
        getTargetSize: (w, h) => ui.TargetImageSize(
            width: w >= h && w > 2048 ? 2048 : null,
            height: h > w && h > 2048 ? 2048 : null));
    try {
      final source = (await codec.getNextFrame()).image;
      try {
        final (frame, (geometry, _, blanks, partial, _)) = await _isoReadingFrame(source);
        if (!identical(source, frame)) frame.dispose();
        if (geometry.sheet.pipes.isEmpty && geometry.gaps.isEmpty &&
            partial.isEmpty) {
          return null;
        }
        final blocked = partial.values.toList();
        final kept = old.sheet.lines.where((l) => !partial.containsKey(l)).toList();
        final observed = _withoutFragments(old.observed, blocked);
        final clear = Map.of(_withoutFragments(old.clear, blocked));
        // Keep ambiguous lists aligned with the surviving OCR locations.
        clear.removeWhere((mm, _) => !observed.containsKey(mm));
        return _IsoInk(
          (lines: kept, pipes: {
            for (final e in old.sheet.pipes.entries)
              if (!partial.containsKey(e.key)) e.key: e.value
          }),
          observed, clear, _withoutFragments(old.page, blocked), old.angles,
          old.starts, old.offsets,
          {for (final e in old.printForward.entries)
            if (!partial.containsKey(e.key)) e.key: e.value},
          {...old.blankSpans, ...blanks},
          partialLabels: blocked,
        );
      } finally {
        source.dispose();
      }
    } finally {
      codec.dispose();
    }
  } catch (_) {
    return null;
  }
}

String _photoDigest(Uint8List bytes) => sha256.convert(bytes).toString();

/// Preflight for the approved photo only. Native OCR can be absent, so a
/// failed pass must not discard the paid response or mark it as checked.
Future<AiScanResult> checkIsoPrints(
  AiScanResult scan,
  Uint8List bytes, {
  required String fingerprint,
  String? savedInk,
  ValueChanged<Map<String, IsoDimensionTrace>>? onMissing,
  ValueChanged<IsoPhotoIndex>? onIndex,
  ValueChanged<Map<String, IsoOffsetHint>>? onOffsetsFound,
  ValueChanged<IsoReadStage>? onStage,
}) async {
  final recover = (onMissing != null || onOffsetsFound != null) && needsIsoPrintHints(scan);
  final envelope = scan.envelope;
  if (envelope == null ||
      scan.isError ||
      envelope['isoSourceHash'] != fingerprint ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(fingerprint)) {
    return scan;
  }
  try {
    final metric = scan.titleBlock.units.trim().toLowerCase() == 'mm';
    var cached = metric ? _IsoInk.unpack(fingerprint, savedInk) : null;
    // Older archives can have a print check but no saved line geometry.
    final inspectTree = metric && onIndex != null &&
        (scan.components.any((c) => c.type == 'tee') || _offsetWithPrints(scan)) &&
        scan.segments.any((s) => _checkablePrint(s) && IsoDimensionTrace.forPart(scan, s.id) == null);
    if (cached == null && !recover && !inspectTree &&
        (scan.hasPrintCheck || !scan.segments.any(_checkablePrint))) {
      return scan;
    }
    var complete = false;
    final upgraded = cached != null && cached.legacy &&
            cached.sheet.pipes.isNotEmpty && cached.offsets.isEmpty
        ? await _upgradeIsoInk(bytes, fingerprint, cached)
        : null;
    cached = upgraded ?? cached;
    List<Rect> partialLabels = cached?.partialLabels ?? const [];
    Map<IsoDotLine, IsoDotLine> blankSpans = cached?.blankSpans ?? const {};
    List<IsoDotLine>? foundLines = cached?.sheet.lines;
    List<IsoDotLine> starts = cached?.starts ?? const [];
    IsoSheetLines? sheet = cached?.sheet;
    List<IsoOffsetPath> offsets = cached?.offsets ?? const [];
    List<Rect> angles = cached?.angles ?? const [];
    final angleConflicts = <String>{};
    final unlocated = <String>{};
    IsoLocations? seen = cached?.observed;
    IsoLocations pageReads = cached?.page ?? const {};
    Map<IsoDotLine, bool> printForward = cached?.printForward ?? const {};
    Map<IsoDotLine, Uint8List> sourcePrints = const {};
    Set<IsoDotLine> headerEnds = const {};
    final clear = cached?.clear ?? await waitForIsoRead(
      (advance) => readLocalIsoLengths(
        bytes,
        (pass) {
          if (pass >= 1 && pass <= PidOcrProgress.orientations) {
            advance(IsoReadStage.values[IsoReadStage.turn1.index + pass - 1]);
          }
        },
        advance: advance,
        allowPlain: metric,
        onDetails: metric && onIndex != null ? (value, ends) {
          sourcePrints = value;
          headerEnds = ends;
        } : null,
        onCompleteRead: () => complete = true,
        onSheet: (geometry) => sheet = geometry,
        onBlankSpans: (spans) => blankSpans = spans,
        onPartialLabels: (boxes) => partialLabels = boxes,
        onPrintDirections: (value) => printForward = value,
        onOutletStarts: (value) => starts = value,
        onPageReads: onIndex == null ? null : (reads) => pageReads = reads,
        onOffsets: (paths) => offsets = paths,
        onAngleLabels: (boxes) => angles = boxes,
        onEvidence: (observed, lines) {
          seen = observed;
          foundLines = lines;
        },
      ),
      onStage: onStage,
    );
    if (clear == null || seen == null || foundLines == null) return scan;
    if (sheet case final geometry?) {
      scan = verifyIsoMarkUnits(scan, geometry, clear, seen!);
    }
    final conflicts = conflictingIsoPrints(
      scan,
      seen!,
      foundLines!,
      unlocated: unlocated,
      angleLabels: angles,
      angleConflicts: angleConflicts,
      partialLabels: partialLabels,
    );
    if (sheet case final geometry?) {
      final detached = conflictingIsoJunctions(scan, seen!, geometry);
      conflicts.addAll(detached);
      unlocated.addAll(detached);
    }
    // Keep the fitter's edits and previous disputes when upgrading a
    // stored result. The original model response is untouched.
    final checked = scan.copyWith(
      printCheck: (
        conflicts: conflicts,
        unlocated: unlocated,
        angles: angleConflicts,
      ),
    );
    final outlet = recover && sheet != null && starts.length == 1
        ? locateIsoOutlet(checked, sheet!, clear, seen!, starts.single)
        : null;
    if (sheet != null && metric && onIndex != null) {
      final freshInk = complete || upgraded != null
          ? _IsoInk(sheet!, seen!, clear, pageReads, angles, starts, offsets,
              printForward, blankSpans, partialLabels: partialLabels,
              detailed: sourcePrints.isNotEmpty || headerEnds.isNotEmpty).pack(fingerprint)
          : null;
      onIndex(IsoPhotoIndex._(fingerprint, sheet!, clear, seen!, angles,
          pageReads, outlet, freshInk, cached != null, checked, printForward,
          offsets, blankSpans, partialLabels, sourcePrints, headerEnds, cached?.detailed ?? false));
    }
    if (recover && seen != null && sheet != null) {
      try {
        onMissing?.call(
          missingIsoPrintHints(checked, seen!, clear, sheet!, angles: angles, outlet: outlet),
        );
        onOffsetsFound?.call(
          isoOffsetHints(
            checked,
            fingerprint,
            sheet!,
            offsets,
            seen!,
            clear,
            angles,
          ),
        );
      } catch (_) {
        // A missing hint must never undo a detected conflict.
        return checked;
      }
    }
    return checked;
  } catch (_) {
    return scan;
  }
}

/// Use the same on-device reader as P&ID. Cap the decoded bitmap before
/// handing it to the native OCR worker, including for large camera photos.
Future<Map<double, List<Rect>>> readLocalIsoLengths(
    Uint8List bytes, ValueChanged<int> onProgress,
    {bool allowPlain = false,
    bool Function(IsoReadStage)? advance,
    VoidCallback? onCompleteRead,
    ValueChanged<IsoLocations>? allNumbers,
    ValueChanged<List<OfflineIsoPrint>>? onOfflinePrints,
    ValueChanged<IsoLocations>? onOfflineExcluded,
    ValueChanged<IsoLocations>? onPageReads,
    ValueChanged<Map<IsoDotLine, bool>>? onPrintDirections,
    void Function(Map<IsoDotLine, Uint8List>, Set<IsoDotLine>)? onDetails,
    ValueChanged<IsoSheetLines>? onSheet,
    ValueChanged<Map<IsoDotLine, IsoDotLine>>? onBlankSpans,
    ValueChanged<List<Rect>>? onPartialLabels,
    ValueChanged<List<IsoDotLine>>? onOutletStarts,
    ValueChanged<List<IsoOffsetPath>>? onOffsets,
    ValueChanged<List<Rect>>? onAngleLabels,
    void Function(IsoLocations, List<IsoDotLine>)? onEvidence}) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final desc = await ui.ImageDescriptor.encoded(buffer);
    try {
      final largeSheet = onDetails != null && math.max(desc.width, desc.height) >= 2400;
      final limit = onEvidence == null || largeSheet ? 1800 : 2048;
      final large = desc.width > limit || desc.height > limit;
      final codec = await desc.instantiateCodec(
          targetWidth: large && desc.width >= desc.height ? limit : null,
          targetHeight: large && desc.height > desc.width ? limit : null);
      try {
        final rawSource = (await codec.getNextFrame()).image;
        ui.Image? normalizedSource;
        ui.Image? deskewedSource;
        IsoPhotoNormalization? photoNorm;
        IsoDeskewTransform? deskew;
        try {
          if (rawSource.width >= 200 && rawSource.height >= 200) {
            final rgbaData =
                await rawSource.toByteData(format: ui.ImageByteFormat.rawRgba);
            if (rgbaData != null) {
              final rgbaBytes = rgbaData.buffer.asUint8List(
                  rgbaData.offsetInBytes, rgbaData.lengthInBytes);
              photoNorm = analyzeIsoPhotoLighting(
                rgbaBytes,
                rawSource.width,
                rawSource.height,
              );
              if (photoNorm != null) {
                photoNorm.applyRgba(
                    rgbaBytes, rawSource.width, rawSource.height);
                normalizedSource = await _uiImageFromRgba(
                    rgbaBytes, rawSource.width, rawSource.height);
              }
              final est = estimateIsoSkewDegrees(
                rgbaBytes,
                rawSource.width,
                rawSource.height,
              );
              if (est.needsDeskew) {
                deskew = IsoDeskewTransform(
                  origW: rawSource.width,
                  origH: rawSource.height,
                  angleDeg: est.angleDeg,
                );
                deskewedSource = await _deskewUiImage(
                    normalizedSource ?? rawSource, est.angleDeg);
              }
            }
          }
          final source = deskewedSource ?? normalizedSource ?? rawSource;
          ui.Image? extra;
          try {
            final (image, (geometry, starts, blank, partial, ends)) = await _isoReadingFrame(source);
            if (!identical(image, source)) extra = image;
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
          if (data == null || advance?.call(IsoReadStage.page) == false) return {};
          final raw = await localWords(
              data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
              bundledOnly: onEvidence != null,
              progress: onEvidence == null || advance != null
                  ? PidOcrProgress(onProgress) : null);
          if (raw == null) {
            if (onOfflinePrints != null) {
              allNumbers?.call({});
              onOfflinePrints(offlineIsoPrints(geometry.sheet, {}, {}, geometry.angleLabels,
                  offsets: geometry.offsets, includeUnread:true));
            }
            return {};
          }
          onAngleLabels?.call(geometry.angleLabels);
          final result = await _diagonalPasses(image, raw, geometry, advance: advance);
          if (advance?.call(IsoReadStage.compare) == false) return {};
          final suppressed = [...geometry.angleLabels, ...partial.values];
          onPartialLabels?.call(partial.values.toList());
          onPageReads?.call(_withoutFragments(
              consistentIsoPageReads(raw, image.width, image.height), partial.values));
          onBlankSpans?.call(blank);
          onPrintDirections?.call(result.directions);
          onOutletStarts?.call(starts);
          onOffsets?.call(geometry.offsets);
          final sourcePrints = <IsoDotLine, Uint8List>{};
          final headerEnds = {...ends};
          final skewDeg = deskew?.angleDeg ?? 0.0;
          final detailed = largeSheet || (onOfflinePrints != null && onEvidence == null)
              ? await _readIsoDetails(desc, image, result.sheet, result.raw,
                  suppressed, geometry.offsets, blank, sourcePrints, headerEnds,
                  deskewAngleDeg: skewDeg,
                  photoNorm: photoNorm)
              : (sheet: result.sheet, raw: result.raw);
          IsoDotLine unskewLine(IsoDotLine l) => deskew == null
              ? l
              : (a: deskew.unskewNorm(l.a), b: deskew.unskewNorm(l.b));
          IsoLocations unskewLocs(IsoLocations m) => deskew == null
              ? m
              : {
                  for (final e in m.entries)
                    e.key: [for (final r in e.value) deskew.unskewRect(r)],
                };
          LocalIsoWitness unskewWitness(LocalIsoWitness w) {
            if (deskew == null) return w;
            if (!w.isOffset) {
              return LocalIsoWitness(
                span: unskewLine(w.span),
                pipe: unskewLine(w.pipe),
                sourcePrint: w.sourcePrint,
                endsAtHeader: w.endsAtHeader,
                label: w.label,
              );
            }
            return LocalIsoWitness.offset(
                  unskewLine(w.pipe),
                  [
                    for (final leg in w.legs)
                      (
                        mm: leg.mm,
                        box: leg.box == Rect.zero
                            ? Rect.zero
                            : deskew.unskewRect(leg.box),
                        span: unskewLine(leg.span),
                      ),
                  ],
                ) ??
                w;
          }
          onSheet?.call(deskew == null
              ? detailed.sheet
              : (
                  lines: [for (final l in detailed.sheet.lines) unskewLine(l)],
                  pipes: {
                    for (final e in detailed.sheet.pipes.entries)
                      unskewLine(e.key): unskewLine(e.value),
                  },
                ));
          onDetails?.call(
            deskew == null
                ? sourcePrints
                : {for (final e in sourcePrints.entries) unskewLine(e.key): e.value},
            deskew == null
                ? headerEnds
                : {for (final l in headerEnds) unskewLine(l)},
          );
          final combined = detailed.raw;
          if (allNumbers != null || onOfflinePrints != null) {
            final seen = onOfflinePrints == null ? null : <double,List<Rect>>{};
            final all = localIsoHints(combined, image.width, image.height,
                allowPlain: true, observed: seen, angleLabels: suppressed);
            if (seen != null) {
              final excluded = <double,List<Rect>>{};
              final prints = offlineIsoPrints(detailed.sheet, seen, all, geometry.angleLabels,
                  offsets: geometry.offsets, excluded:excluded, includeUnread:true,
                  sourcePrints: sourcePrints, headerEnds: headerEnds,
                  blankSpans: blank, partialLabels: partial.values.toList());
              if (allNumbers != null && prints.isNotEmpty) {
                final route = traceIsoRoute(prints);
                if (route.valves.isNotEmpty) {
                  await _readValveBodyLabels(desc, combined, route, prints, all,
                      deskewAngleDeg: skewDeg,
                      photoNorm: photoNorm);
                }
              }
              allNumbers?.call(unskewLocs(all));
              onOfflinePrints!(deskew == null
                  ? prints
                  : [
                      for (final p in prints)
                        (
                          box: deskew.unskewRect(p.box),
                          readings: p.readings,
                          witness: unskewWitness(p.witness),
                        ),
                    ]);
              onOfflineExcluded?.call(unskewLocs(excluded));
            } else {
              allNumbers?.call(unskewLocs(all));
            }
          }
          final observed = onEvidence == null ? null : <double, List<Rect>>{};
          final hints = localIsoHints(combined, image.width, image.height,
              allowPlain: allowPlain,
              observed: observed,
              angleLabels: suppressed);
          if (observed != null) {
            onEvidence!(
              unskewLocs(observed),
              deskew == null
                  ? detailed.sheet.lines
                  : [for (final l in detailed.sheet.lines) unskewLine(l)],
            );
          }
          if (result.complete) onCompleteRead?.call();
          return unskewLocs(hints);
          } finally {
            extra?.dispose();
          }
        } finally {
          deskewedSource?.dispose();
          normalizedSource?.dispose();
          rawSource.dispose();
        }
      } finally {
        codec.dispose();
      }
    } finally {
      desc.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

typedef IsoLocations = Map<double, List<Rect>>;

/// A request to inspect unassigned ink. It can return a rectangle, never
/// a number to put in the field or a link to save with the run.
class IsoPrintSearch {
  const IsoPrintSearch(this.scan, this.id);
  final AiScanResult scan;
  final String id;

  bool get possibleAngle => scan.isAnglePrint(id) && scan.printUnlocated(id);

  /// A locally disputed symbol is a point to inspect, never an assignment.
  /// Its original coordinates survive removal of the false length.
  Offset? get angleLabel {
    if (!possibleAngle ||
        id.isEmpty ||
        !scan.recordedPrintConflicts.contains(id) ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(scan.sourceHash ?? '')) {
      return null;
    }
    final part = scan.segments.where((s) => s.id == id).singleOrNull;
    if (part == null || part.userConfirmed || part.auxiliary) return null;
    final result = scan.envelope?['result'];
    if (result is! Map || result['segments'] is! List) return null;
    final raw = (result['segments'] as List)
        .whereType<Map>()
        .where((row) => row['id'] == id)
        .singleOrNull;
    return readIsoMark(scan.envelope, raw)?.label;
  }

  Rect? possibleBox(IsoLocations observed, List<IsoDotLine> lines) {
    if (possibleAngle) return null;
    final run = scan.segments.where((s) => s.id == id).singleOrNull;
    if (run == null ||
        !_checkablePrint(run) ||
        !scan.printUnlocated(id) ||
        !scan.recordedPrintConflicts.contains(id) ||
        scan.sharedPrints.contains(id) ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(scan.sourceHash ?? '')) {
      return null;
    }
    final mm = scanDimensionMm(run)!;
    final ink = observed[mm]?.singleOrNull;
    if (ink == null) return null;
    final span = isoPrintedSpan(lines, ink.center);
    if (span == null) return null;
    // Two readings, one physical print. Avoid labels elsewhere on the
    // drawing, even when one happens to match a disputed dimension.
    double? alternative;
    for (final entry in observed.entries) {
      if ((mm - entry.key).abs() <= kDimensionTextToleranceMm) continue;
      for (final box in entry.value) {
        if (isoPrintedSpan(lines, box.center) != span) continue;
        if (alternative != null ||
            entry.value.length != 1 ||
            !ink.contains(box.center) ||
            !box.contains(ink.center)) {
          return null;
        }
        alternative = entry.key;
      }
    }
    if (alternative == null) return null;
    for (final other in scan.segments) {
      if (other.id == id) continue;
      final n = scanDimensionMm(other);
      if (n != null &&
          ((n - mm).abs() <= kDimensionTextToleranceMm ||
              (n - alternative).abs() <= kDimensionTextToleranceMm)) {
        return null;
      }
      final pin = localIsoPin(scan, other.id, other.dimensionMm);
      if (pin != null && isoPrintedSpan(lines, pin.box.center) == span) {
        return null;
      }
    }
    final result = scan.envelope?['result'];
    if (result is! Map || result['segments'] is! List) return null;
    for (final row in (result['segments'] as List).whereType<Map>()) {
      if (row['id'] == id) continue;
      final mark = readIsoMark(scan.envelope, row);
      if (mark == null) continue;
      bool near(Offset a, Offset b) => (a - b).distance <= .018;
      if (ink.inflate(.018).contains(mark.label) ||
          isoPrintedSpan(lines, mark.label) == span ||
          near(mark.a, span.a) && near(mark.b, span.b) ||
          near(mark.a, span.b) && near(mark.b, span.a)) {
        return null;
      }
    }
    return ink;
  }
}

/// Keep a leg distinct from a full pipe dimension in all review screens.
class IsoOffsetHint {
  const IsoOffsetHint._(this._run, this.trace, this.box, this.total);
  final AiSegment _run;
  final IsoDimensionTrace trace;
  final Rect box;
  final double total;

  bool matches(AiSegment run, String? hash) =>
      hash == trace.hash &&
      !run.userConfirmed &&
      run.id == _run.id &&
      run.fromId == _run.fromId &&
      run.toId == _run.toId &&
      run.partialProjections.length == _run.partialProjections.length &&
      _run.partialProjections.entries.every(
        (e) =>
            run.partialProjections.containsKey(e.key) &&
            run.partialProjections[e.key] == e.value,
      );
}

/// Match all offsets by topology before looking at their numbers. When a
/// sheet has more than one offset, require two independent elbow neighbours.
/// Neither list order nor the size of the projections resolves ambiguity.
Map<String, IsoOffsetHint> isoOffsetHints(
  AiScanResult scan,
  String hash,
  IsoSheetLines sheet,
  List<IsoOffsetPath> paths,
  IsoLocations observed,
  IsoLocations clear,
  List<Rect> angles,
) {
  final result = scan.envelope?['result'];
  if (paths.isEmpty ||
      hash != scan.sourceHash ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
      result is! Map ||
      result['segments'] is! List ||
      scan.titleBlock.units.trim().toLowerCase() != 'mm') {
    return const {};
  }
  final header = result['titleBlock'];
  if (header is! Map ||
      header['units']?.toString().trim().toLowerCase() != 'mm') {
    return const {};
  }
  final rows = (result['segments'] as List).whereType<Map>().toList();
  final anchor = _IsoAnchors(scan, sheet, clear, rows);
  final multiple =
      paths.length > 1 ||
      scan.segments
              .where(
                (s) =>
                    s.partialProjections.isNotEmpty ||
                    s.projections.length >= 2,
              )
              .length >
          1;
  final claims = <IsoOffsetPath, List<AiSegment>>{};
  for (final run in anchor.parts) {
    if (run.id.isEmpty ||
        run.userConfirmed ||
        !_hasOffsetLegs(run) ||
        scanDimensionMm(run) != null ||
        (run.rawDimension?.trim().isNotEmpty ?? false) ||
        scan.printConflicts.contains(run.id) ||
        scan.printUnlocated(run.id) ||
        scan.isAnglePrint(run.id) ||
        scan.segments.where((s) => s.id == run.id).singleOrNull != run) {
      continue;
    }
    final row = rows.where((r) => r['id'] == run.id).singleOrNull;
    if (row == null || row['dimensionLine'] != null) continue;
    final left = anchor.neighbour(run, run.fromId, run.refFrom);
    final right = anchor.neighbour(run, run.toId, run.refTo);
    if ((multiple || run.partialProjections.length == 2) &&
        (left == null || right == null || left == right)) {
      continue;
    }
    final match = paths
        .where((p) => anchor.connects(p.pipe, left, right))
        .singleOrNull;
    if (match == null ||
        match.legs.length != run.partialProjections.length ||
        match.legs.any(anchor.reserved.containsKey) ||
        paths.any((p) => p != match && p.legs.any(match.legs.contains))) {
      continue;
    }
    (claims[match] ??= []).add(run);
  }
  final hints = <String, IsoOffsetHint>{};
  for (final claim in claims.entries) {
    final run = claim.value.singleOrNull;
    if (run == null) continue;
    final hint = _readOffset(
      run,
      hash,
      sheet.lines,
      claim.key.legs,
      anchor,
      observed,
      clear,
      angles,
    );
    if (hint != null) hints[run.id] = hint;
  }
  return Map.unmodifiable(hints);
}

int? _offsetAxis(String name) {
  final v = axisVector(name);
  if (v == null) return null;
  if (v.x != 0) return 0;
  return v.y != 0 ? 1 : 2;
}

// Resolve equal prints by axis. Both adjacent pipes must independently
// identify the same missing leg on the dashed triangle. Comparing parallel
// lines works in normalized image space, including rotated sheets.
IsoDotLine? _planarLeg(AiSegment run, _IsoAnchors anchor, Set<IsoDotLine> path) {
  final votes = <IsoDotLine>{};
  final entries = run.partialProjections.entries;
  final missing = _offsetAxis(entries.singleWhere((e) => e.value == null).key);
  for (final (node, ref) in [(run.fromId, run.refFrom), (run.toId, run.refTo)]) {
    final neighbour = anchor.verifiedNeighbour(run, node, ref);
    if (neighbour == null) return null;
    final (:pipe, :peer) = neighbour;
    final direction = peer.direction;
    if (direction is! String ||
        peer.projections.isNotEmpty ||
        peer.partialProjections.isNotEmpty) {
      return null;
    }
    final along = _offsetAxis(direction);
    if (along == null || !entries.any((e) => _offsetAxis(e.key) == along)) {
      return null;
    }
    final u = pipe.b - pipe.a;
    final parallel = path.where((line) {
      final v = line.b - line.a;
      return (v.dx * u.dy - v.dy * u.dx).abs() < .10 * v.distance * u.distance;
    }).singleOrNull;
    if (parallel == null) return null;
    votes.add(missing == along
        ? parallel
        : path.singleWhere((l) => l != parallel));
  }
  return votes.singleOrNull;
}

IsoOffsetHint? _readOffset(
  AiSegment run,
  String hash,
  List<IsoDotLine> lines,
  Set<IsoDotLine> path,
  _IsoAnchors anchor,
  IsoLocations observed,
  IsoLocations clear,
  List<Rect> angles,
) {
  final axes = <int>{};
  final known = <double>{};
  for (final e in run.partialProjections.entries) {
    final axis = _offsetAxis(e.key);
    if (axis == null || !axes.add(axis)) return null;
    final n = e.value;
    if (n != null) {
      if (!n.isFinite || n == 0) return null;
      known.add(n.abs());
    }
  }
  if (axes.length != path.length ||
      known.length != path.length - 1 ||
      run.partialProjections.values.where((v) => v == null).length != 1 ||
      angles.any((r) => path.contains(isoPrintedSpan(lines, r.center)))) {
    return null;
  }
  final found = <IsoDotLine, IsoDimensionTrace>{};
  for (final e in observed.entries) {
    for (final box in e.value) {
      final span = isoPrintedSpan(lines, box.center);
      if (span == null || !path.contains(span)) continue;
      if (found.containsKey(span) ||
          !e.key.isFinite ||
          e.key <= 0 ||
          clear[e.key]?.contains(box) != true) {
        return null;
      }
      found[span] = IsoDimensionTrace(span.a, span.b, box.center, e.key, hash);
    }
  }
  if (found.length != path.length) return null;
  final IsoDimensionTrace trace;
  if (path.length == 2) {
    final missing = _planarLeg(run, anchor, path);
    if (missing == null) return null;
    final other = path.singleWhere((line) => line != missing);
    if (found[other]!.mm != known.single) return null;
    trace = found[missing]!;
  } else {
    final values = found.values.map((t) => t.mm).toSet();
    if (values.length != path.length || !values.containsAll(known)) return null;
    trace = found.values.singleWhere((t) => !known.contains(t.mm));
  }
  final box = clear[trace.mm]!.singleWhere((r) => r.center == trace.label);
  final total = skewLengthMm(
    run.partialProjections.map((k, v) => MapEntry(k, v ?? trace.mm)),
  );
  return total == null ? null : IsoOffsetHint._(run, trace, box, total);
}

/// Restore only a missing reading filled from the same sheet. Preserve
/// independent edits such as the pipe size, material and direction.
AiSegment? withoutIsoLine(AiScanResult original, AiSegment part) {
  final raw = original.segments.where((s) => s.id == part.id).singleOrNull;
  if (raw == null ||
      !_missingPrint(raw) ||
      part.projections.isNotEmpty ||
      part.partialProjections.isNotEmpty ||
      (IsoUnreadLine.forReading(original, part) == null &&
          (part.printLink == null || IsoDimensionTrace.forReading(original, part) == null))) {
    return null;
  }
  return part.copyWith(
    dimensionMm: null,
    rawDimension: raw.rawDimension,
    printLink: null,
    confidence: raw.confidence,
    userConfirmed: false,
  );
}

/// A pair of independently read numbers on exactly the same print.
/// This is only a location to compare until the fitter chooses a number.
class IsoReadingPair extends IsoDimensionTrace {
  final double otherMm;
  const IsoReadingPair._(super.a, super.b, super.label, super.mm, super.hash, this.otherMm);

  IsoDimensionTrace? chosen(double value) => value == mm || value == otherMm
      ? IsoDimensionTrace(a, b, label, value, hash)
      : null;
}

IsoReadingPair? _comparisonAt(
  IsoDotLine line, List<(double, Rect)> readings,
  IsoLocations observed, IsoLocations clear, List<IsoDotLine> lines, String hash,
) {
  if (readings.length != 2) return null;
  final (mm, box) = readings.first;
  final other = readings.last.$1;
  if (!mm.isFinite || mm <= 0 || !other.isFinite || other <= 0 ||
      clear[mm]?.isEmpty != true || clear[other]?.isEmpty != true) {
    return null;
  }
  final pair = IsoReadingPair._(line.a, line.b, box.center, mm, hash, other);
  return pair.alternative(observed, lines) == other ? pair : null;
}

/// A physical witness span is selectable even if its text is missing.
/// Only an actual reading can be linked or offered to the dimension field.
sealed class IsoLinePlace {
  Offset get a;
  Offset get b;
  Offset get label;
}

final class IsoUnreadLine implements IsoLinePlace {
  const IsoUnreadLine._(this.location);
  final IsoManualSpan location;
  IsoDotLine get span => location.span;

  static IsoUnreadLine? forReading(AiScanResult scan, AiSegment part) {
    final location = part.manualSpan;
    final original = scan.segments.where((s) => s.id == part.id).singleOrNull;
    if (location == null || location.hash != scan.sourceHash ||
        original == null || original.fromId != part.fromId || original.toId != part.toId ||
        !part.userConfirmed || part.auxiliary || part.printLink != null ||
        part.projectionsConfirmed || part.dimensionMm == null ||
        scan.printUnlocated(part.id) || scan.printConflicts.contains(part.id)) {
      return null;
    }
    return IsoUnreadLine._(location);
  }

  @override
  Offset get a => span.a;
  @override
  Offset get b => span.b;
  @override
  Offset get label => (a + b) / 2;
}

/// Local, opt-in line picker. No assignment is made by the value, list
/// order or the scale of the photo. The fitter must choose and save a line.
class IsoLineRequest {
  const IsoLineRequest(this.scan, this.id, {this.suggestions = const {}});
  final AiScanResult scan;
  final String id;
  final Map<String, IsoDimensionTrace> suggestions;

  List<IsoDimensionTrace> choices(
    IsoSheetLines sheet,
    IsoLocations clear,
    IsoLocations observed, {
    List<Rect> angles = const [],
    IsoOutletOrigin? outlet,
  }) => places(sheet, clear, observed, angles: angles, outlet: outlet)
      .whereType<IsoDimensionTrace>().toList();

  List<IsoLinePlace> places(
    IsoSheetLines sheet,
    IsoLocations clear,
    IsoLocations observed, {
    List<Rect> angles = const [],
    IsoOutletOrigin? outlet,
  }) {
    final hash = scan.sourceHash;
    final result = scan.envelope?['result'];
    final run = scan.segments.where((s) => s.id == id).singleOrNull;
    if (hash == null ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
        result is! Map ||
        result['segments'] is! List ||
        run == null ||
        !_missingPrint(run) ||
        !needsIsoPrintHints(scan) ||
        scan.printConflicts.contains(id) ||
        scan.printUnlocated(id) ||
        scan.isAnglePrint(id) ||
        suggestions.containsKey(id) ||
        sheet.pipes.isEmpty) {
      return const [];
    }
    final rows = (result['segments'] as List).whereType<Map>().toList();
    final raw = rows.where((r) => r['id'] == id).singleOrNull;
    if (raw == null ||
        raw['dimensionLine'] != null ||
        raw['fromId'] != run.fromId ||
        raw['toId'] != run.toId) {
      return const [];
    }

    final anchor = _IsoAnchors(scan, sheet, clear, rows);
    final taken = <IsoPrintLink>[
      for (final s in scan.segments)
        if (s.printLink case final link? when link.hash == hash) link,
      for (final hint in suggestions.values)
        if (hint.hash == hash) hint.link,
    ];
    final left = anchor.neighbour(run, run.fromId, run.refFrom);
    final right = anchor.neighbour(run, run.toId, run.refTo);
    final tees = anchor.teeEnds(run);
    final excluded = {
      ...anchor.reserved.keys,
      for (final other in scan.segments)
        if (other.manualSpan case final span? when other.id != id && span.hash == hash)
          ...sheet.pipes.keys.where(span.matches),
      for (final r in angles) isoPrintedSpan(sheet.lines, r.center),
      for (final link in taken) isoPrintedSpan(sheet.lines, link.mark.label),
    };
    // When the AI missed runs or left a tee unresolved, a lone label
    // without AI coordinates can still belong to an already measured
    // neighbour. Do not offer it again. Distinct repeats stay eligible.
    if (sheet.pipes.length > anchor.parts.length ||
        (anchor.parts.where(_missingPrint).singleOrNull == run &&
            scan.components.any((c) => c.type == 'tee' && c.branchId == id))) {
      for (final peer in anchor.parts) {
        if (peer == run ||
            peer.confidence != AiConfidence.high ||
            anchor.conflicts.contains(peer.id) ||
            scanUsesProjection(peer) ||
            scanDimensionMismatch(peer)) {
          continue;
        }
        final mm = scanDimensionMm(peer);
        if (mm == null) continue;
        final only = observed[mm]?.singleOrNull;
        if (only != null && clear[mm]?.singleOrNull == only) {
          excluded.add(isoPrintedSpan(sheet.lines, only.center));
        }
      }
    }
    final role = anchor.uniqueRole();
    if (id == outlet?.id && outlet!.matches(scan)) return const [];
    final branchOptions = anchor._outletOptions(
      {for (final p in anchor.parts.where(_missingPrint)) p.id},
      observed, outlet, rows,
    )[id];
    final options = <IsoDimensionTrace>[];
    final ink = <IsoDotLine, List<(double, Rect)>>{};
    for (final entry in observed.entries) {
      final mm = entry.key;
      if (!mm.isFinite || mm <= 0) continue;
      for (final box in entry.value) {
        final line = isoPrintedSpan(sheet.lines, box.center);
        if (line == null || excluded.contains(line)) continue;
        if (role != null && (id == role.id) != (line == role.line)) continue;
        if (branchOptions != null && !branchOptions.contains(line)) continue;
        final pipe = sheet.pipes[line];
        if (pipe == null) continue;
        final readings = ink[line] ??= [];
        readings.add((mm, box));
        if (readings.length > 1) continue;
        if (clear[mm]?.contains(box) != true ||
            taken.any(
              (link) =>
                  link.sameLine((a: line.a, b: line.b, label: box.center)),
            ) ||
            !anchor.connects(pipe, left, right) ||
            !tees.every((t) => anchor.fitsTee(t.tee, t.peers, id, pipe)) ||
            sheet.pipes.values.any((other) => _coversRun(pipe, other))) {
          continue;
        }
        options.add(IsoDimensionTrace(line.a, line.b, box.center, mm, hash));
      }
    }
    options.removeWhere((t) => ink[(a: t.a, b: t.b)]?.length != 1);
    // Before the fitter identifies the start, each run can occupy only
    // its two positions in the forward and reverse walks. Do not let a
    // clear terminal print become a candidate for a middle run.
    final parts = anchor.parts;
    bool canOfferUnread() =>
        scan.printConflicts.isEmpty && !scan.isError &&
        parts.every((p) {
          final row = rows.where((r) => r['id'] == p.id).singleOrNull;
          return row != null && row['dimensionLine'] == null &&
              row['dimensionMm'] == null && row['rawDimension'] == null &&
              row['fromId'] == p.fromId && row['toId'] == p.toId &&
              row['refFrom'] == p.refFrom && row['refTo'] == p.refTo &&
              !scan.printUnlocated(p.id) && !scan.isAnglePrint(p.id) &&
              (p.slope ?? '').trim().isEmpty &&
              (_missingPrint(p) ||
                  p.userConfirmed && p.projections.isEmpty &&
                      p.partialProjections.isEmpty && !p.projectionsConfirmed &&
                      // A typed value doesn't orient the route. Only a
                      // verified print link can exclude the opposite end.
                      (p.printLink == null ||
                          anchor._confirmedSpan(p, observed) != null));
        });
    final unreadEnds = <IsoUnreadLine>[];
    final terminals = parts.where((p) => p.fromId == null || p.toId == null).toList();
    if (parts.length >= 4 &&
        parts.length <= 64 &&
        terminals.length == 2 &&
        parts.every(_missingPrint) &&
        anchor.reserved.isEmpty &&
        taken.isEmpty &&
        sheet.pipes.length == parts.length) {
      final start = terminals.first.id;
      final missing = {for (final p in parts) if (p.id != start) p.id};
      bool end(IsoDotLine line) {
        final pipe = sheet.pipes[line]!;
        bool joined(Offset p) => sheet.pipes.entries.any(
          (e) => e.key != line && anchor.touches(e.value, p),
        );
        return joined(pipe.a) != joined(pipe.b);
      }
      // Count geometric ends before looking at OCR. A disputed or
      // unreadable terminal must not promote a middle span to an end.
      final candidates = sheet.pipes.keys.where(end).toList();
      final reducer = scan.components.any((c) => c.type == 'reducer');
      final walks = <IsoDotLine, Map<String, IsoDotLine>>{};
      if (candidates.length == (reducer ? 4 : 2)) {
        for (final line in candidates) {
          final walk = anchor._chain(missing, observed, trialEnd: (start, line));
          if (walk.length == parts.length - 1) walks[line] = {start: line, ...walk};
        }
      }
      final ends = walks.keys.toList();
      final other = terminals.last.id;
      if (ends.length == 2 &&
          walks[ends.first]![other] == ends.last &&
          walks[ends.last]![other] == ends.first) {
        final possible = {for (final walk in walks.values) walk[id]!};
        options.removeWhere((t) => !possible.contains((a: t.a, b: t.b)));
        for (final line in possible) {
          if (excluded.contains(line) ||
              sheet.pipes.values.any((p) => _coversRun(sheet.pipes[line]!, p))) {
            continue;
          }
          final readings = ink[line];
          if (readings == null) {
            // A geometric choice only. A typed number cannot establish
            // the reading direction or consume the other end's print.
            if (terminals.contains(run) && canOfferUnread()) {
              unreadEnds.add(IsoUnreadLine._(IsoManualSpan(hash, line, sheet.pipes[line]!)));
            }
            continue;
          }
          final pair = _comparisonAt(line, readings, observed, clear, sheet.lines, hash);
          if (pair != null) options.add(pair);
        }
      }
    }
    final places = <IsoLinePlace>[...options, ...unreadEnds];
    // For a complete three-stroke offset with no AI dimensions, the
    // middle is identifiable, but the two ends are interchangeable.
    // A lone OCR number must not masquerade as the only possible end.
    if (role != null && scan.components.length == 2 &&
        canOfferUnread()) {
      for (final entry in sheet.pipes.entries) {
        final line = entry.key, pipe = entry.value;
        if ((id == role.id) != (line == role.line) ||
            excluded.contains(line) || !anchor.connects(pipe, left, right) ||
            sheet.pipes.values.any((other) => _coversRun(pipe, other)) ||
            options.any((t) => t.a == line.a && t.b == line.b)) {
          continue;
        }
        final readings = ink[line];
        if (readings == null) {
          places.add(IsoUnreadLine._(IsoManualSpan(hash, line, pipe)));
        } else {
          final pair = _comparisonAt(line, readings, observed, clear, sheet.lines, hash);
          if (pair != null) places.add(pair);
        }
      }
    }
    places.sort((a, b) {
      final x = a.label.dx.compareTo(b.label.dx);
      return x != 0 ? x : a.label.dy.compareTo(b.label.dy);
    });
    return places;
  }
}

/// Geometry for a repeated print while its neighbour is disputed.
/// Deliberately has no length, link or selectable line interface.
final class IsoPendingPrint {
  const IsoPendingPrint._(this.compareId, this._hash, this._line, this._box);
  final String compareId;
  final String _hash;
  final IsoDotLine _line;
  final Rect _box;
}

/// Index for the active sheet. Only the image observations can be cached.
/// Verify the source fingerprint again when opening an editor.
class IsoPhotoIndex {
  IsoPhotoIndex._(
    this._hash,
    this._sheet,
    this._clear,
    this._observed,
    this._angles,
    this._pageReads,
    this._outlet,
    this.freshInk,
    this.reusedInk,
    this._source,
    this._printForward,
    this._offsets,
    this._blankSpans,
    this._partialLabels,
    this._sourcePrints,
    this._headerEnds,
    this._needsDetailRead,
  );
  final Set<IsoDotLine> _headerEnds;
  final Map<IsoDotLine, Uint8List> _sourcePrints;
  final bool _needsDetailRead;
  final List<Rect> _partialLabels;
  final Map<IsoDotLine, IsoDotLine> _blankSpans;
  final List<IsoOffsetPath> _offsets;
  final Map<IsoDotLine, bool> _printForward;
  final AiScanResult _source;
  List<OfflineIsoPrint> get offlinePrints =>
      offlineIsoPrints(_sheet, _observed, _clear, _angles,
          offsets: _offsets, sourcePrints: _sourcePrints, headerEnds: _headerEnds);

  // A metric preflight includes plain numbers. It never retained which
  // labels had explicit units, so let the fitter confirm mm again. Do not
  // bring AI segment IDs, approvals or edited values into a fresh drawing.
  late final OfflineIsoPage? _offlinePage = _makeOfflinePage();

  OfflineIsoPage? offlinePageFor(String? fingerprint) =>
      fingerprint == _hash ? _offlinePage : null;

  OfflineIsoPage? _makeOfflinePage() {
    // A cached detail pass has no original glyphs. Rebuild the offline
    // view from the photo so a partial route never acquires open ends.
    if (_needsDetailRead || (!reusedInk && freshInk == null)) return null;
    final excluded = <double, List<Rect>>{};
    final prints = offlineIsoPrints(_sheet, _observed, _clear, _angles,
        offsets: _offsets, excluded: excluded, includeUnread: true,
        sourcePrints: _sourcePrints, headerEnds: _headerEnds,
        blankSpans: _blankSpans, partialLabels: _partialLabels);
    if (!prints.any((p) => p.readings.isNotEmpty)) return null;
    return (
      strict: const <double, List<Rect>>{},
      all: _clear,
      excluded: excluded,
      prints: prints,
    );
  }

  late final photoPins = IsoPhotoPins(
    _source, _observed, _clear, _sheet, angles: _angles,
  );

  IsoDimensionTrace? traceFor(AiScanResult scan, AiSegment part) {
    if (scan.sourceHash != _hash || !identical(scan.envelope, _source.envelope) ||
        part.userConfirmed || part.printLink != null || part.auxiliary ||
        scan.printUnlocated(part.id) || scan.printConflicts.contains(part.id)) {
      return null;
    }
    final original = _source.segments.where((s) => s.id == part.id).singleOrNull;
    if (original == null || original.fromId != part.fromId || original.toId != part.toId ||
        original.refFrom != part.refFrom || original.refTo != part.refTo ||
        original.dn != part.dn || scanDimensionMm(original) != scanDimensionMm(part)) {
      return null;
    }
    final trace = photoPins._trace(part.id);
    return trace?.mm == scanDimensionMm(part) ? trace : null;
  }
  /// A completed local read or a geometry upgrade of verified saved OCR.
  final String? freshInk;
  final bool reusedInk;
  final IsoOutletOrigin? _outlet;
  bool get requiresOutletCheck => _outlet?.previewOnly == true;
  IsoDotLine? outletFor(IsoLineRequest request) =>
      request.id == _outlet?.id && request.scan.sourceHash == _hash &&
              _outlet!.matches(request.scan)
          ? _outlet!.stroke
          : null;
  final IsoLocations _pageReads;
  final String _hash;
  final IsoSheetLines _sheet;
  final IsoLocations _clear, _observed;
  final List<Rect> _angles;

  IsoPhotoIndex? forPhoto(String? fingerprint) =>
      _hash == fingerprint ? this : null;

  Rect? pendingBox(IsoLocations? index, IsoPendingPrint print) {
    if (print._hash != _hash || !identical(index, _clear) ||
        !_sheet.pipes.containsKey(print._line) ||
        isoPrintedSpan(_sheet.lines, print._box.center) != print._line ||
        !_observed.values.any((boxes) => boxes.contains(print._box))) {
      return null;
    }
    return print._box;
  }

  /// A display-only crop from this verified page. A stored measurement or
  /// an approximate AI location cannot unlock an ambiguous number.
  Rect? checkedRepeat(IsoLocations? index, IsoDimensionTrace trace) {
    if (trace is! _RepeatedPrint || trace.hash != _hash ||
        !identical(index, _clear) ||
        _observed[trace.mm]?.contains(trace.box) != true) {
      return null;
    }
    final span = isoPrintedSpan(_sheet.lines, trace.label);
    return span != null && span.a == trace.a && span.b == trace.b &&
        _sheet.pipes.containsKey(span) ? trace.box : null;
  }

  /// Re-evaluate the route from saved selections only. Never reuse
  /// guesses after unlinking a line, undoing an edit or changing sheets.
  Map<String, IsoDimensionTrace> afterSelection(
    AiScanResult scan, {
    Map<String, IsoDimensionTrace>? disputes,
    Map<String, IsoUnreadLine>? unread,
    Map<String, IsoPendingPrint>? waitingFor,
  }) {
    if (disputes != null && _source.printConflicts.isNotEmpty &&
        identical(_source.envelope, scan.envelope)) {
      final suggestions = reviewIsoOffsetPrints(_source, scan, _observed,
          _clear, _sheet, angles: _angles, disputes: disputes);
      if (suggestions.isNotEmpty || disputes.isNotEmpty) return suggestions;
    }
    if (scan.sourceHash != _hash ||
        scan.segments.length < 3 ||
        scan.segments.length > 64) {
      return const {};
    }
    final linked = scan.segments.any((s) => s.printLink != null || s.manualSpan != null);
    if (!linked && (unread == null || scan.segments.length < 4 ||
        !scan.segments.any(_checkablePrint))) {
      return const {};
    }
    final hints = missingIsoPrintHints(scan, _observed, _clear, _sheet,
        angles: _angles, disputes: disputes, unread: unread, waitingFor: waitingFor, outlet: _outlet);
    // Initial ink hints already come from the original scan pass.
    return linked ? hints : const {};
  }

  // Cache only unassigned evidence. A review can claim more lines between
  // two visits to this screen, even for equal printed lengths.
  final _byPart = <String, List<IsoLinePlace>>{};
  List<double?> choicesFor(
    AiScanResult scan,
    AiSegment run,
    List<AiSegment> reviewed,
    Map<String, IsoDimensionTrace> suggestions,
  ) {
    if (scan.sourceHash != _hash ||
        !_missingPrint(run) ||
        suggestions.containsKey(run.id)) {
      return const [];
    }
    final original = scan.segments.where((r) => r.id == run.id).singleOrNull;
    if (original == null ||
        original.fromId != run.fromId ||
        original.toId != run.toId) {
      return const [];
    }
    final options = _byPart.putIfAbsent(
      run.id,
      () => IsoLineRequest(scan, run.id)
          .places(_sheet, _clear, _observed, angles: _angles, outlet: _outlet),
    );
    // Resolving or undoing an earlier run changes which prints are
    // reserved. Keep the unassigned candidates in the cache, then filter
    // against the current review, including disputed readings.
    final linked = [
      for (final s in reviewed)
        if (s.printLink case final link?) link,
      for (final suggestion in suggestions.values)
        if (suggestion.hash == _hash) suggestion.link,
    ];
    return [
      for (final t in options)
        if (!linked.any((link) => link.sameLine((a: t.a, b: t.b, label: t.label))) &&
            !reviewed.any((s) => s.manualSpan?.matches((a: t.a, b: t.b)) == true))
          t is IsoDimensionTrace && t is! IsoReadingPair ? t.mm : null,
    ];
  }
}

/// Share one pass across segment edits, never between different rasters.
class IsoLocationCache {
  IsoLocationCache({this.reader = readRaster});
  final Future<Map?> Function(Uint8List) reader;
  static Future<Map?> readRaster(Uint8List png) =>
      localWords(png, bundledOnly: true);
  ui.Image? _image;
  List<IsoDotLine> lines = const [];
  Map<IsoDotLine, IsoDotLine> _pipes = const {};
  IsoDotLine? pipeFor(IsoDotLine span, IsoLocations? index) =>
      index != null && identical(index, _index) ? _pipes[span] : null;
  Future<IsoLocations?>? _pending;
  bool _plain = false;
  IsoLocations? _index;
  IsoLocations? _observed;
  IsoLocations _pageReads = const {};
  Map<IsoDotLine, bool> _printForward = const {};
  bool? printForward(IsoDotLine span, IsoLocations? index) =>
      index != null && identical(index, _index) ? _printForward[span] : null;
  List<Rect> _angles = const [];
  IsoOutletOrigin? _outlet;
  List<IsoLinePlace> availableLines(
    IsoLineRequest request,
    IsoLocations? index,
  ) {
    final observed = _observed;
    if (index == null || observed == null || !identical(index, _index)) {
      return const [];
    }
    return request.places(
      (lines: lines, pipes: _pipes),
      index,
      observed,
      angles: _angles,
      outlet: _outlet,
    );
  }

  // Ambiguous OCR boxes are display evidence only. They must never be
  // exposed through the selectable index or reused for a different raster.
  double? alternative(IsoLocations? index, IsoDimensionTrace trace) {
    final observed = _observed;
    if (observed == null || index == null || !identical(index, _index)) {
      return null;
    }
    return trace.alternative(observed, lines);
  }

  // Do not feed this into the assignable index, suggestions or CUT.
  double? pageReading(IsoLocations? index, IsoDimensionTrace trace) {
    final other = alternative(index, trace);
    if (other == null) return null;
    final span = isoPrintedSpan(lines, trace.label);
    return [trace.mm, other].where((mm) =>
        _pageReads[mm]?.where((r) =>
          r.contains(trace.label) && isoPrintedSpan(lines, r.center) == span
        ).singleOrNull != null).singleOrNull;
  }

  /// The union includes any leading digit omitted in just one pass.
  /// This rectangle is display evidence only.
  Rect? comparisonBox(IsoLocations? index, IsoDimensionTrace trace) {
    final other = alternative(index, trace);
    if (other == null) return null;
    final span = isoPrintedSpan(lines, trace.label);
    bool same(Rect r) =>
        r.contains(trace.label) && isoPrintedSpan(lines, r.center) == span;
    final a = _observed?[trace.mm]?.where(same).singleOrNull;
    final b = _observed?[other]?.where(same).singleOrNull;
    return a == null || b == null ? null : a.expandToInclude(b);
  }

  Rect? possibleBox(IsoLocations? index, IsoPrintSearch search) {
    final observed = _observed;
    if (observed == null || index == null || !identical(index, _index)) {
      return null;
    }
    return search.possibleBox(observed, lines);
  }

  Future<IsoLocations?> locate(
    ui.Image image, {
    required bool allowPlain,
    IsoPhotoIndex? verified,
  }) {
    if (_image?.isCloneOf(image) == true &&
        _plain == allowPlain &&
        _pending != null) {
      return _pending!;
    }
    clear();
    _plain = allowPlain;
    _image = image.clone();
    if (verified != null && allowPlain) {
      lines = verified._sheet.lines;
      _pipes = verified._sheet.pipes;
      _index = verified._clear;
      _observed = verified._observed;
      _pageReads = verified._pageReads;
      _printForward = verified._printForward;
      _angles = verified._angles;
      _outlet = verified._outlet;
      return _pending = Future.value(_index);
    }
    return _pending = _read(image.clone(), allowPlain);
  }

  Future<IsoLocations?> _read(ui.Image source, bool plain) async {
    ui.Image? extra;
    try {
      final (image, (geometry, _, _, partial, _)) = reader == readRaster
          ? await _isoReadingFrame(source)
          : (source, await _detectDots(source));
      if (!identical(image, source)) extra = image;
      final width = image.width, height = image.height;
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) return null;
      final raw = await reader(
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes));
      final result = raw != null && reader == readRaster
          ? await _diagonalPasses(image, raw, geometry)
          : null;
      final sheet = result?.sheet ?? geometry.sheet;
      if (_image?.isCloneOf(source) == true && _plain == plain) {
        lines = sheet.lines;
        _pipes = sheet.pipes;
      }
      if (raw == null) return null;
      final combined = result?.raw ?? raw;
      final observed = <double, List<Rect>>{};
      final index = localIsoHints(combined, width, height,
          allowPlain: plain,
          observed: observed,
          angleLabels: [...geometry.angleLabels, ...partial.values]);
      if (_image?.isCloneOf(source) == true && _plain == plain) {
        _index = index;
        _observed = observed;
        _pageReads = _withoutFragments(
            consistentIsoPageReads(raw, width, height), partial.values);
        _printForward = result?.directions ?? const {};
        _angles = geometry.angleLabels;
      }
      return index;
    } catch (_) {
      return null;
    } finally {
      extra?.dispose();
      source.dispose();
    }
  }

  void clear() {
    _image?.dispose();
    _image = null;
    _pending = null;
    _index = null;
    _observed = null;
    _pageReads = const {};
    _printForward = const {};
    _angles = const [];
    _outlet = null;
    lines = const [];
    _pipes = const {};
  }
}

class _RepeatedPrint extends IsoDimensionTrace {
  _RepeatedPrint(IsoDotLine line, this.box, double mm, String hash)
      : super(line.a, line.b, box.center, mm, hash);
  final Rect box;
}

/// Optional visual evidence from the original, unedited scan. Coordinates are
/// never used as measurements and only annotate an independently located print.
class IsoDimensionTrace implements IsoLinePlace {
  const IsoDimensionTrace(this.a, this.b, this.label, this.mm, this.hash,
      {bool uniqueHighConfidence = false})
      : _uniqueHighConfidence = uniqueHighConfidence;
  final bool _uniqueHighConfidence;
  @override
  final Offset a, b, label;
  final double mm;
  final String hash;

  IsoPrintLink get link => IsoPrintLink(hash, mm, (a: a, b: b, label: label));

  static IsoDimensionTrace? forReading(AiScanResult scan, AiSegment part) {
    final pin = part.printLink;
    if (pin == null) return forPart(scan, part.id);
    final source = scan.segments.where((s) => s.id == part.id).singleOrNull;
    if (source == null ||
        !part.userConfirmed ||
        part.auxiliary ||
        part.projectionsConfirmed ||
        pin.hash != scan.sourceHash ||
        pin.mm != part.dimensionMm ||
        part.fromId != source.fromId ||
        part.toId != source.toId ||
        scan.printUnlocated(part.id)) {
      return null;
    }
    final m = pin.mark;
    return IsoDimensionTrace(m.a, m.b, m.label, pin.mm, pin.hash);
  }

  static IsoDimensionTrace? forPart(AiScanResult scan, String id) {
    if (scan.printUnlocated(id)) return null;
    return _read(scan, id);
  }

  static IsoDimensionTrace? _read(AiScanResult scan, String id) {
    final source = scan.segments.where((s) => s.id == id).singleOrNull;
    final hash = scan.envelope?['isoSourceHash'];
    final result = scan.envelope?['result'];
    if (source == null ||
        source.auxiliary ||
        scanUsesProjection(source) ||
        scanDimensionMismatch(source) ||
        source.confidence == AiConfidence.low ||
        source.confidence == AiConfidence.unknown ||
        hash is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
        result is! Map ||
        result['segments'] is! List) {
      return null;
    }
    final mm = scanDimensionMm(source);
    final raw = (result['segments'] as List)
        .whereType<Map>()
        .where((s) => s['id'] == id)
        .singleOrNull;
    if (mm == null) return null;
    final mark = readIsoMark(scan.envelope, raw);
    if (mark == null) return null;
    final (a: a, b: b, label: c) = mark;
    final unique = source.confidence == AiConfidence.high &&
        !scan.segments.any((s) {
          if (s.id == id) return false;
          final value = scanDimensionMm(s);
          return value != null &&
              (value - mm).abs() <= kDimensionTextToleranceMm;
        });
    return IsoDimensionTrace(a, b, c, mm, hash, uniqueHighConfidence: unique);
  }

  // A coarse AI trace can follow the pipe rather than its dimension line.
  // Never recover by number alone. Require a single original length, a
  // single local print centred on two joined dots, and both endpoints.
  IsoDotLine? _offsetSpan(List<Rect> places, List<IsoDotLine> lines) {
    if (!_uniqueHighConfidence || places.length != 1) return null;
    final ink = places.single.center;
    final printed = isoPrintedSpan(lines, ink);
    if (printed == null) return null;
    final length = (b - a).distance;
    final limit = math.min(.12, length * .38);
    if ((label - ink).distance > math.min(.14, length * .47)) return null;

    // Use a wider exclusion region than the acceptance region. A second
    // plausible pair can belong to a parallel run whose text OCR missed.
    bool closeEnds(IsoDotLine line, double tolerance) =>
        ((a - line.a).distance <= tolerance &&
            (b - line.b).distance <= tolerance) ||
        ((a - line.b).distance <= tolerance &&
            (b - line.a).distance <= tolerance);
    if (!closeEnds(printed, limit) ||
        lines.any((line) => line != printed && closeEnds(line, limit * 1.65))) {
      return null;
    }
    final direct = (printed.a - a).distance < (printed.b - a).distance;
    final da = (direct ? printed.a : printed.b) - a;
    final db = (direct ? printed.b : printed.a) - b;
    // Either one endpoint is already on its dot, or the two ends moved
    // together by nearly the same offset from the pipe centreline.
    if (math.min(da.distance, db.distance) > .025 &&
        (da - db).distance > math.min(.045, length * .15)) {
      return null;
    }
    return printed;
  }

  /// Show a second reading only for the same ink on the same unique
  /// dimension line. A repeated value elsewhere is never evidence here.
  double? alternative(IsoLocations observed, List<IsoDotLine> lines) {
    final span = isoPrintedSpan(lines, label);
    if (span == null) return null;
    final d = b - a, e = span.b - span.a;
    if ((d.dx * e.dy - d.dy * e.dx).abs() > .5 * d.distance * e.distance) {
      return null;
    }
    bool atMark(Rect box) =>
        box.contains(label) && isoPrintedSpan(lines, box.center) == span;
    final ink = observed[mm]?.where(atMark).singleOrNull;
    if (ink == null) return null;
    double? other;
    for (final entry in observed.entries) {
      if ((entry.key - mm).abs() <= kDimensionTextToleranceMm) continue;
      for (final box in entry.value.where(atMark)) {
        if (other != null ||
            !ink.contains(box.center) ||
            !box.contains(ink.center)) {
          return null;
        }
        other = entry.key;
      }
    }
    return other;
  }

  /// Refuse a tie even when both printed numbers agree.
  Rect? match(List<Rect> places, {List<IsoDotLine> lines = const []}) {
    final nearby = places.where((b) => b.inflate(.018).contains(label));
    if (nearby.isNotEmpty) return nearby.singleOrNull;
    // A rough model coordinate and a locally read number can be distinct
    // boxes on the same line, especially after a quarter turn.
    final span = isoPrintedSpan(lines, label) ?? _offsetSpan(places, lines);
    if (span == null) return null;
    final d = b - a, e = span.b - span.a;
    // A crossing dimension through the approximate label is not evidence.
    if ((d.dx * e.dy - d.dy * e.dx).abs() > .5 * d.distance * e.distance) {
      return null;
    }
    return places
        .where((b) => isoPrintedSpan(lines, b.center) == span)
        .singleOrNull;
  }
}

/// A labelled field measurement has no numerical value. The drawing is
/// evidence for where to measure, never for a length inferred from pixels.
class IsoFieldMeasurement {
  const IsoFieldMeasurement._(this._mark);
  final IsoMark? _mark;

  static IsoFieldMeasurement? forPart(AiScanResult scan, String id) {
    final part = scan.segments.where((s) => s.id == id).singleOrNull;
    if (part == null ||
        part.auxiliary ||
        part.projections.isNotEmpty ||
        part.dimensionMm != null ||
        part.rawDimension?.trim() != '?') {
      return null;
    }
    final result = scan.envelope?['result'];
    final hash = scan.sourceHash;
    if (scan.printUnlocated(id) ||
        hash == null ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
        result is! Map ||
        result['segments'] is! List) {
      return const IsoFieldMeasurement._(null);
    }
    final raw = (result['segments'] as List)
        .whereType<Map>()
        .where((s) => s['id'] == id)
        .singleOrNull;
    if (raw == null ||
        raw['rawDimension']?.toString().trim() != '?' ||
        raw['dimensionMm'] != null) {
      return const IsoFieldMeasurement._(null);
    }
    return IsoFieldMeasurement._(readIsoMark(scan.envelope, raw));
  }

  /// A question mark has no OCR number to corroborate it. Require the
  /// original image, one centred span, both dots and no competing number.
  Rect? locate(List<IsoDotLine> lines, IsoLocations? numbers) {
    final mark = _mark;
    if (mark == null || numbers == null) return null;
    final span = isoPrintedSpan(lines, mark.label);
    if (span == null) return null;
    final tolerance = math.min(.018, (span.b - span.a).distance * .1);
    bool near(Offset p, Offset q) => (p - q).distance <= tolerance;
    if (!(near(mark.a, span.a) && near(mark.b, span.b) ||
        near(mark.a, span.b) && near(mark.b, span.a))) {
      return null;
    }
    final box = Rect.fromCenter(center: mark.label, width: .046, height: .068)
        .intersect(const Rect.fromLTWH(0, 0, 1, 1));
    for (final rect in numbers.values.expand((boxes) => boxes)) {
      if (rect.overlaps(box) || isoPrintedSpan(lines, rect.center) == span) {
        return null;
      }
    }
    return box;
  }
}
