import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../../database/local_record_owner.dart';
import 'pid_dexpi.dart';
import 'pid_reader.dart';
import 'pid_project.dart';

final _sheetFont = (FontLoader('PidSheetText')
      ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf')))
    .load();

const pidXmlRevision = 11;

Future<PidProject> openPidXml(Uint8List bytes, String filename, LocalRecordOwner owner) async {
  final id = 'xml-${sha256.convert(bytes)}';
  final previous = await PidStore.get(id, owner);
  const revision = pidXmlRevision;
  if (previous != null && await PidStore.xmlRevision(id, owner) >= revision) return previous;
  final sheet = await compute(readDexpiSheet, (bytes, filename));
  final result = await renderPidXmlSheet(sheet);
  final p = PidProject(
      id,
      filename,
      result.drawing,
      result.notes,
      'dexpi',
      industryFromLabels(result.notes),
      (unplaced: sheet.layout.unplaced, artworkSkipped: sheet.unrendered));
  owner.requireCurrent();
  if (previous == null) {
    await PidStore.put(p, owner, ifAbsent: true, xmlRevision: revision);
  } else {
    await PidStore.refreshXml(p, revision, owner);
  }
  return await PidStore.get(id, owner) ?? p;
}

Future<({PidDrawing drawing, List<PidNote> notes})> renderPidXmlSheet(DexpiSheet sheet) async {
  await _sheetFont;
  final recorder = ui.PictureRecorder(), canvas = ui.Canvas(recorder);
  const scale = 2.5;
  canvas.scale(scale);
  canvas.clipRect(ui.Rect.fromLTWH(0, 0, sheet.width.toDouble(), sheet.height.toDouble()));
  canvas.drawColor(ui.Color(sheet.background), ui.BlendMode.src);
  final paint = ui.Paint()..isAntiAlias = true;
  for (final s in sheet.strokes) {
    final path = ui.Path()..moveTo(s.points.first.dx, s.points.first.dy);
    for (final p in s.points.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    paint
      ..color = ui.Color(s.color)
      ..style = s.fill ? ui.PaintingStyle.fill : ui.PaintingStyle.stroke
      ..strokeWidth = s.weight;
    if (s.fill) path.close();
    if (s.dashed && !s.fill) {
      final dashed = ui.Path();
      final step = math.max(s.weight * 7, 3.0);
      for (final metric in path.computeMetrics()) {
        for (double u = 0; u < metric.length; u += step) {
          dashed.addPath(
              metric.extractPath(u, math.min(metric.length, u + step * .64)), ui.Offset.zero);
        }
      }
      canvas.drawPath(dashed, paint);
    } else {
      canvas.drawPath(path, paint);
    }
  }
  final notes = <PidNote>[];
  for (final t in sheet.labels) {
    final builder = ui.ParagraphBuilder(ui.ParagraphStyle(
        textDirection: ui.TextDirection.ltr,
        fontFamily: 'PidSheetText',
        fontSize: t.height,
        maxLines: 1))
      ..pushStyle(ui.TextStyle(color: ui.Color(t.color)))
      ..addText(t.text);
    final para = builder.build()..layout(const ui.ParagraphConstraints(width: 10000));
    final naturalWidth = para.maxIntrinsicWidth, h = para.height;
    var w = naturalWidth;
    final frame = t.frame;
    if (frame != null && frame.contains(t.at) && t.angle.abs() < 1e-8) {
      final leftRoom = t.at.dx - frame.left, rightRoom = frame.right - t.at.dx;
      final inset = math.min(t.height / 2, math.min(leftRoom, rightRoom));
      final available = t.align.startsWith('Right')
          ? leftRoom - inset
          : t.align.startsWith('Center')
              ? 2 * math.min(leftRoom, rightRoom) - inset
              : rightRoom - inset;
      if (available > 0) w = math.min(naturalWidth, available);
    }
    final x = t.align.startsWith('Right')
        ? -w
        : t.align.startsWith('Center')
            ? -w / 2
            : 0.0;
    final y = t.align.endsWith('Top')
        ? 0.0
        : t.align.endsWith('Center')
            ? -h / 2
            : -h;
    canvas.save();
    canvas.translate(t.at.dx, t.at.dy);
    canvas.rotate(t.angle);
    canvas.translate(x, y);
    if (naturalWidth > 0) canvas.scale(w / naturalWidth, 1);
    canvas.drawParagraph(para, ui.Offset.zero);
    canvas.restore();
    final c = math.cos(t.angle), s = math.sin(t.angle);
    ui.Offset turn(double u, double v) => t.at + ui.Offset(u * c - v * s, u * s + v * c);
    final pts = [turn(x, y), turn(x + w, y), turn(x + w, y + h), turn(x, y + h)];
    final box = pts
        .map((p) => ui.Rect.fromPoints(p, p))
        .reduce((a, b) => a.expandToInclude(b))
        .intersect(ui.Rect.fromLTWH(0, 0, sheet.width.toDouble(), sheet.height.toDouble()));
    if (!box.isEmpty) notes.add(PidNote(t.text, box));
    para.dispose();
  }
  final drawing = recorder.endRecording();
  Future<Uint8List> png(ui.Picture p, int w, int h) async {
    final img = await p.toImage(w, h);
    try {
      final b = await img.toByteData(format: ui.ImageByteFormat.png);
      if (b == null) throw const FormatException('dexpiGeometry');
      return b.buffer.asUint8List(b.offsetInBytes, b.lengthInBytes);
    } finally {
      img.dispose();
    }
  }

  try {
    final large = await png(drawing, (sheet.width * scale).ceil(), (sheet.height * scale).ceil());
    final small = ui.PictureRecorder(), scaled = ui.Canvas(small)..scale(1 / scale);
    scaled.drawPicture(drawing);
    final pic = small.endRecording();
    try {
      return (
        drawing: PidDrawing(sheet.width, sheet.height, await png(pic, sheet.width, sheet.height),
            sheet.layout.parts, large),
        notes: notes
      );
    } finally {
      pic.dispose();
    }
  } finally {
    drawing.dispose();
  }
}
