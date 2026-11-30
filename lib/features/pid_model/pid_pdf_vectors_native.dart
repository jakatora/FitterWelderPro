import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:pdfium_dart/pdfium_dart.dart' as native;
import 'package:pdfrx_engine/pdfrx_engine.dart' as pdf;
import 'pid_project.dart' show PidNote;
import 'pid_vector_anchor.dart';

typedef _Segment = ({Offset a, Offset b});
typedef _Path = ({List<_Segment> lines, int rgb, double width, bool filled});
typedef _Run = ({_Segment segment, int rgb, double width});

Future<List<PidVectorAnchor>> readPidVectorAnchors(
    File source, int pageIndex, List<PidNote> labels) async {
  if (labels.isEmpty) return [];
  await pdf.pdfrxInitialize(tmpPath: Directory.systemTemp.path);
  final doc = await pdf.PdfDocument.openFile(source.path);
  try {
    if (pageIndex < 0 || pageIndex >= doc.pages.length || doc.permissions?.allowsCopying == false) {
      return [];
    }
    final page = doc.pages[pageIndex], w = page.width, h = page.height;
    // Capture plain values only. All native pointers are scoped to this callback.
    final module = pdf.Pdfrx.pdfiumModulePath;
    return await doc.useNativeDocumentHandle(
        (address) => compute(_readPage, (address, pageIndex, w, h, labels, module)));
  } finally {
    await doc.dispose();
  }
}

List<PidVectorAnchor> _readPage((int, int, double, double, List<PidNote>, String?) input) {
  final (address, pageIndex, w, h, labels, module) = input;
  final api = native.getPdfium(modulePath: module);
  final page = api.FPDF_LoadPage(native.FPDF_DOCUMENT.fromAddress(address), pageIndex);
  if (page == nullptr) return [];
  try {
    return using((arena) {
      final matrix = arena<native.FS_MATRIX>();
      final xy = arena<Float>(2), device = arena<Int>(2), mode = arena<Int>(2);
      final rgba = arena<UnsignedInt>(4), thick = arena<Float>();
      final count = api.FPDFPage_CountObjects(page);
      if (count <= 0 || count > 24000 || w <= 0 || h <= 0) return <PidVectorAnchor>[];
      final paths = <_Path>[];
      int total = 0;
      final resolution = 65536 / math.max(w, h),
          dw = (w * resolution).round(),
          dh = (h * resolution).round();
      if (dw <= 0 || dh <= 0) return <PidVectorAnchor>[];
      for (int i = 0; i < count; i++) {
        final obj = api.FPDFPage_GetObject(page, i);
        // Forms can have nested clip paths and transforms. Leave these to the raster reader.
        if (obj == nullptr ||
            api.FPDFPageObj_GetType(obj) != 2 ||
            api.FPDFPageObj_GetDashCount(obj) != 0) {
          continue;
        }
        if (api.FPDFPath_GetDrawMode(obj, mode, mode + 1) == 0 || mode[1] == 0) continue;
        final n = api.FPDFPath_CountSegments(obj);
        if (n < 2 || n > 1800) continue;
        total += n;
        if (total > 140000) return <PidVectorAnchor>[];
        if (api.FPDFPageObj_GetStrokeColor(obj, rgba, rgba + 1, rgba + 2, rgba + 3) == 0 ||
            rgba[3] < 220 ||
            api.FPDFPageObj_GetStrokeWidth(obj, thick) == 0 ||
            api.FPDFPageObj_GetMatrix(obj, matrix) == 0) {
          continue;
        }
        final m = matrix.ref;
        final weight = thick.value * math.sqrt((m.a * m.d - m.b * m.c).abs());
        final rgb = (rgba[0] << 16) | (rgba[1] << 8) | rgba[2];
        final list = <_Segment>[];
        Offset? last, first;
        bool curved = false, outside = false;
        for (int j = 0; j < n; j++) {
          final s = api.FPDFPath_GetPathSegment(obj, j);
          if (s == nullptr || api.FPDFPathSegment_GetPoint(s, xy, xy + 1) == 0) {
            outside = true;
            break;
          }
          final x = m.a * xy[0] + m.c * xy[1] + m.e, y = m.b * xy[0] + m.d * xy[1] + m.f;
          if (api.FPDF_PageToDevice(page, 0, 0, dw, dh, 0, x, y, device, device + 1) == 0) {
            outside = true;
            break;
          }
          final p = Offset(device[0] / dw * w, device[1] / dh * h);
          if (!p.isFinite || p.dx < -.2 || p.dy < -.2 || p.dx > w + .2 || p.dy > h + .2) {
            outside = true;
            break;
          }
          final kind = api.FPDFPathSegment_GetType(s);
          if (kind == 2) {
            first = p;
          } else if (kind == 0 && last != null && (last - p).distance > .035) {
            list.add((a: last, b: p));
          } else if (kind == 1) {
            curved = true;
          }
          if (api.FPDFPathSegment_GetClose(s) != 0 &&
              first != null &&
              (first - p).distance > .035) {
            list.add((a: p, b: first));
            last = first;
          } else {
            last = p;
          }
        }
        if (!outside && !curved && list.isNotEmpty) {
          paths.add((lines: list, rgb: rgb, width: weight, filled: mode[0] != 0));
        }
      }
      return _match(paths, labels, w, h);
    });
  } finally {
    api.FPDF_ClosePage(page);
  }
}

List<PidVectorAnchor> _match(List<_Path> paths, List<PidNote> labels, double w, double h) {
  final edge = math.max(w, h);
  double separation(Offset a, Offset b) => (a - b).distance;
  final runs = <_Run>[], symbols = <Rect>[];
  for (final p in paths) {
    final lines = p.lines;
    // A process-line stroke must consist exclusively of straight, open orthogonal segments.
    final orthogonal = lines
        .every((s) => math.min((s.b.dx - s.a.dx).abs(), (s.b.dy - s.a.dy).abs()) < edge * .0002);
    final neutral = ((p.rgb >> 16) & 255) < 125 &&
        ((p.rgb >> 8) & 255) < 125 &&
        (p.rgb & 255) < 125 &&
        (((p.rgb >> 16) & 255) - (p.rgb & 255)).abs() < 15 &&
        (((p.rgb >> 8) & 255) - (p.rgb & 255)).abs() < 15;
    final closedOutline =
        lines.length >= 3 && separation(lines.first.a, lines.last.b) < edge * .0001;
    if (neutral && !p.filled && orthogonal && !closedOutline && lines.length <= 24 && p.width > 0) {
      for (final s in lines) {
        final len = separation(s.a, s.b);
        if (len > edge * .0035 && len < edge * .48) {
          runs.add((segment: s, rgb: p.rgb, width: p.width));
        }
      }
    }
    if (orthogonal || p.filled || lines.length < 5 || lines.length > 120) continue;
    var bounds = Rect.fromPoints(lines.first.a, lines.first.b);
    for (final s in lines.skip(1)) {
      bounds = bounds.expandToInclude(Rect.fromPoints(s.a, s.b));
    }
    final long = bounds.longestSide, short = bounds.shortestSide;
    if (long < edge * .002 ||
        long > edge * .035 ||
        short <= 0 ||
        long / short < 1.48 ||
        long / short > 3.1) {
      continue;
    }
    final vertical = bounds.height > bounds.width;
    // Valve glyphs have a closure or diagonal crossing in the middle and transverse end edges.
    bool transverse(_Segment s) =>
        (vertical ? (s.b.dy - s.a.dy).abs() : (s.b.dx - s.a.dx).abs()) < long * .065 &&
        separation(s.a, s.b) > short * .72;
    if (!lines.any(transverse)) continue;
    if (!lines.any(
        (s) => (s.b.dx - s.a.dx).abs() > short * .16 && (s.b.dy - s.a.dy).abs() > short * .16)) {
      continue;
    }
    if (!symbols.any((r) =>
        separation(r.center, bounds.center) < long * .15 &&
        (r.longestSide - long).abs() < long * .15)) {
      symbols.add(bounds);
    }
  }
  if (runs.length > 5000 || symbols.length > 2400) return [];
  final cell = math.max(.1, edge * .001);
  final endpoints = <(int, int), List<_Run>>{};
  for (final run in runs) {
    for (final p in [run.segment.a, run.segment.b]) {
      (endpoints[((p.dx / cell).floor(), (p.dy / cell).floor())] ??= []).add(run);
    }
  }
  Set<_Run> adjacent(Offset a, Offset b, double tolerance) {
    final nearby = <_Run>{};
    for (final p in [a, b]) {
      for (var x = ((p.dx - tolerance) / cell).floor();
          x <= ((p.dx + tolerance) / cell).floor();
          x++) {
        for (var y = ((p.dy - tolerance) / cell).floor();
            y <= ((p.dy + tolerance) / cell).floor();
            y++) {
          final candidates = endpoints[(x, y)];
          if (candidates != null) nearby.addAll(candidates);
        }
      }
    }
    return nearby;
  }

  final validTag = RegExp(r'^(?:[A-Z]{1,5}[-.]?\d{1,5}[A-Z]?|\d{2}\.\d{2}\.\d{2})$');
  final tagNotes = labels.where((n) => validTag.hasMatch(n.text.trim().toUpperCase())).toList();
  if (tagNotes.length > 3500) return [];
  Offset norm(Offset p) => Offset(p.dx / w, p.dy / h);
  final matches = <(PidNote, Rect, Offset, Offset, List<_Run>)>[];
  for (final box in symbols) {
    final center = box.center, vertical = box.height > box.width;
    final a = vertical ? box.topCenter : box.centerLeft,
        b = vertical ? box.bottomCenter : box.centerRight;
    final tol = math.max(edge * .00020, box.shortestSide * .13);
    final atPort = adjacent(a, b, tol).where((r) {
      final s = r.segment;
      if (vertical != ((s.a.dy - s.b.dy).abs() > (s.a.dx - s.b.dx).abs())) return false;
      return [s.a, s.b].any((v) => separation(v, a) <= tol || separation(v, b) <= tol);
    }).toList();
    if (atPort.isEmpty) continue;
    final ranked = <(PidNote, double)>[];
    for (final n in tagNotes) {
      final rect = Rect.fromLTRB(n.box.left * w, n.box.top * h, n.box.right * w, n.box.bottom * h);
      final dist = separation(rect.center, center);
      if (dist < box.longestSide * 1.7 &&
          !rect.contains(center) &&
          ((rect.center.dx - center.dx).abs() * (vertical ? 1 : 0) +
                  (rect.center.dy - center.dy).abs() * (vertical ? 0 : 1)) >=
              box.shortestSide * .42) {
        ranked.add((n, dist));
      }
    }
    ranked.sort((a, b) => a.$2.compareTo(b.$2));
    if (ranked.isEmpty ||
        ranked.length > 1 && ranked[1].$2 - ranked.first.$2 < box.shortestSide * .55) {
      continue;
    }
    matches.add((ranked.first.$1, box, a, b, atPort));
  }
  final results = <PidVectorAnchor>[];
  for (final (note, box, a, b, atPort) in matches) {
    if (matches.where((m) => m.$1 == note).length != 1) continue;
    final reached = atPort.toSet();
    final pending = atPort.toList();
    final tol = math.max(edge * .00011, box.shortestSide * .045);
    while (pending.isNotEmpty && reached.length <= 160) {
      final current = pending.removeLast();
      for (final other in adjacent(current.segment.a, current.segment.b, tol)) {
        if (reached.contains(other) ||
            other.rgb != current.rgb ||
            (other.width - current.width).abs() > current.width * .09) {
          continue;
        }
        if ([current.segment.a, current.segment.b].any((q) =>
            separation(q, other.segment.a) <= tol || separation(q, other.segment.b) <= tol)) {
          reached.add(other);
          pending.add(other);
        }
      }
    }
    if (reached.length > 160) continue;
    results.add(PidVectorAnchor(note.text, note.box, norm(a), norm(b),
        [for (final r in reached) (norm(r.segment.a), norm(r.segment.b))]));
  }
  return results;
}
