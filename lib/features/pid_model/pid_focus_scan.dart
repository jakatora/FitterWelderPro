import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'pid_info.dart';
import 'pid_project.dart';
import 'pid_printed_arrow.dart';
import 'pid_reader.dart';

typedef PidFocusCrop = ({Uint8List bytes, Rect fraction});

PidFocusCrop cropForPidRecognition((Uint8List, Rect) input) {
  final source = decodePidImage(input.$1),
      area = input.$2.intersect(const Rect.fromLTWH(0, 0, 1, 1));
  if (area.isEmpty) throw const FormatException('selection');
  final x = (area.left * source.width).floor(),
      y = (area.top * source.height).floor();
  final w = (area.right * source.width).ceil() - x,
      h = (area.bottom * source.height).ceil() - y;
  if (w < 24 || h < 24) throw const FormatException('selection');
  final cropped = img.copyCrop(source, x: x, y: y, width: w, height: h);
  var bytes = img.encodePng(cropped);
  if (bytes.length > maxDrawingBytes) {
    bytes = img.encodeJpg(cropped, quality: 96);
  }
  return (
    bytes: bytes,
    fraction: Rect.fromLTRB(x / source.width, y / source.height,
        (x + w) / source.width, (y + h) / source.height)
  );
}

/// Convert clockwise OCR output back to the upright crop chosen on the sheet.
PidNote unrotateFocusNote(PidNote note, int turns, int width, int height) {
  Offset undo(Offset p) => switch (turns % 4) {
        1 => Offset(p.dy, height - p.dx),
        2 => Offset(width - p.dx, height - p.dy),
        3 => Offset(width - p.dy, p.dx),
        _ => p,
      };
  return PidNote(
      note.text,
      Rect.fromPoints(undo(note.box.topLeft), undo(note.box.bottomRight)),
      note.translations,
      (note.readingTurns - turns) % 4,
      note.pdfText,note.numericReads);
}

Rect _mapBox(Rect r, Offset Function(Offset) map) =>
    Rect.fromPoints(map(r.topLeft), map(r.bottomRight));

bool _hardware(PidKind kind) => {
      PidKind.valve,
      PidKind.pump,
      PidKind.reducer,
      PidKind.instrument,
      PidKind.evrb,
      PidKind.plateExchanger,
      PidKind.tubeExchanger,
      PidKind.shellPlate,
      PidKind.tank,
      PidKind.equipment
    }.contains(kind);

List<PipeTrace> placeFocusedParts(
    List<PipeTrace> local, int width, int height, Rect area) {
  Offset map(Offset p) => Offset(area.left + area.width * p.dx / width,
      area.top + area.height * p.dy / height);
  final bounds = Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
  final result = <PipeTrace>[];
  for (final t in local) {
    if (!_hardware(t.info.kind) || t.length <= 0) continue;
    final first = Offset(t.x1, t.y1), last = Offset(t.x2, t.y2);
    final box = t.info.evidence ?? Rect.fromPoints(first, last).inflate(2.5);
    // A symbol cut off by the crop boundary cannot be placed reliably.
    if (!bounds.deflate(1).contains(box.topLeft) ||
        !bounds.deflate(1).contains(box.bottomRight)) { continue; }
    final a = map(first), b = map(last), evidence = _mapBox(box, map);
    final json = t.info.toJson()
      ..['source'] = PidSource.candidate.name
      ..['box'] = [evidence.left, evidence.top, evidence.right, evidence.bottom]
      ..['from'] = ''
      ..['to'] = ''
      ..['route'] = '';
    result.add(PipeTrace(a.dx, a.dy, b.dx, b.dy, t.ink, PidInfo.read(json)));
  }
  return result;
}

PipeTrace? existingForFocusedPart(PipeTrace part, List<PipeTrace> parts) {
  final box = part.info.evidence!,
      pos = Offset((part.x1 + part.x2) / 2, (part.y1 + part.y2) / 2);
  PipeTrace? best;
  var distance = double.infinity;
  for (final p in parts) {
    if (!_hardware(p.info.kind) && p.info.kind != PidKind.nozzle) continue;
    final center = Offset((p.x1 + p.x2) / 2, (p.y1 + p.y2) / 2);
    final delta = (center - pos).distance;
    final sameTag = part.info.tag.isNotEmpty && part.info.tag == p.info.tag;
    // A long label box can contain another nearby valve. Compare physical
    // centres as well as the symbol boxes and never merge on a tag alone.
    final tolerance =
        math.max(3.0, math.min(12.0, math.max(part.length, p.length) * .43));
    if (delta > tolerance * (sameTag ? 1.4 : 1) || delta >= distance) continue;
    if (!sameTag &&
        !box.inflate(2).contains(center) &&
        p.info.evidence?.inflate(2).contains(pos) != true) { continue; }
    best = p;
    distance = delta;
  }
  return best;
}

Future<List<PipeTrace>> readFocusedPidArea(
    PidDrawing sheet, Rect fraction, List<PidNote> saved) async {
  final crop =
      await compute(cropForPidRecognition, (sheet.displayImage, fraction));
  final drawing = await compute(readPidDrawing, crop.bytes);
  final r = crop.fraction;
  final area = Rect.fromLTRB(r.left * sheet.width, r.top * sheet.height,
      r.right * sheet.width, r.bottom * sheet.height);
  final notes = <PidNote>[];
  Offset local(Offset p) => Offset(
      (p.dx - area.left) * drawing.width / area.width,
      (p.dy - area.top) * drawing.height / area.height);
  for (final n in saved) {
    if (area.contains(n.box.topLeft) && area.contains(n.box.bottomRight)) {
      notes.add(PidNote(n.text, _mapBox(n.box, local), n.translations,
          n.readingTurns, n.pdfText,n.numericReads));
    }
  }
  final ocr = await readPidWords(crop.bytes, drawing);
  if (ocr != null) {
    for (final row in (ocr['notes'] as List).cast<Map>()) {
      final n = unrotateFocusNote(PidNote.read(row), ocr['turns'] as int,
          drawing.width, drawing.height);
      if (notes.any((p) =>
          p.box.overlaps(n.box) &&
          (p.pdfText ||
              (p.text == n.text &&
                  (p.box.center - n.box.center).distance <
                      math.max(3.0, n.box.shortestSide))))) { continue; }
      notes.add(n);
    }
  }
  final found = await readPidPhotographicParts(drawing, notes, crop.bytes, 0);
  return placeFocusedParts(found, drawing.width, drawing.height, area);
}

Rect pidFocusBounds(PipeTrace t) => t.info.evidence ??
    Rect.fromPoints(Offset(t.x1,t.y1),Offset(t.x2,t.y2)).inflate(3);

/// Only additions are offered. In particular a manually labelled pipe may
/// overlap one end of a longer newly detected run.
List<PipeTrace> newPidSheetParts(List<PipeTrace> detected,List<PipeTrace> existing,
    {Uint8List? preview}) {
  img.Image? page;
  // Older readings may end on both sides of an arrow. A narrow uncovered
  // patch at that spot is not another pipe. Keep both saved sides intact.
  bool arrowFragment(PipeTrace whole, PipeTrace span) {
    if (preview == null || span.length > 36 ||
        (Offset(span.x1,span.y1) - Offset(whole.x1,whole.y1)).distance < 24 ||
        (Offset(span.x2,span.y2) - Offset(whole.x2,whole.y2)).distance < 24) {
      return false;
    }
    final raster = page ??= img.decodePng(preview);
    if (raster == null) return false;
    final mark = printedPipeArrowOnRaster(raster, span, const []);
    return mark != null && mark.fraction > 0 && mark.fraction < 1;
  }

  final kept = [...existing], result = <PipeTrace>[];
  for(final t in detected) {
    if(t.length<2) continue;
    if(t.info.kind == PidKind.pipe) {
      final additions=newPidPipeSpans(t,kept).where((p) => !arrowFragment(t, p)).toList();
      kept.addAll(additions);
      result.addAll(additions);
      continue;
    }
    if(!_hardware(t.info.kind) && t.info.kind!=PidKind.nozzle) continue;
    if(t.info.evidence==null || existingForFocusedPart(t,kept)!=null) continue;
    if(t.info.tag.isNotEmpty && kept.any((p) => p.info.kind==t.info.kind && p.info.tag==t.info.tag &&
        (t.info.kind!=PidKind.nozzle || t.info.to==p.info.to))) { continue; }
    result.add(t);
    kept.add(t);
  }
  return result;
}

PidDrawing _reopenSheet(PidDrawing sheet) {
  var raw=readPidDrawing(sheet.displayImage);
  if(raw.width!=sheet.width || raw.height!=sheet.height) raw=readPidDrawing(sheet.preview);
  if(raw.width!=sheet.width || raw.height!=sheet.height) throw const FormatException('dimensions');
  return raw;
}

Future<List<PipeTrace>> readPidSheetAdditions(PidDrawing sheet,List<PidNote> notes,List<PipeTrace> parts) async {
  final raw = await compute(_reopenSheet, sheet);
  final found = await readPidPhotographicParts(raw, notes, sheet.displayImage, 0);
  return compute(_filterAdditions, (found, parts, raw.preview));
}

List<PipeTrace> _filterAdditions((List<PipeTrace>, List<PipeTrace>, Uint8List) job) {
  return newPidSheetParts(job.$1, job.$2, preview: job.$3);
}
