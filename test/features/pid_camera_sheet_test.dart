import 'dart:ui';
import 'dart:math' as math;
import 'package:cut_list_app/features/pid_model/pid_printed_arrow.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';

img.Image target() {
  final pic = img.Image(width: 1280, height: 960);
  final paper = img.ColorRgb8(246, 247, 245),
      ink = img.ColorRgb8(20, 25, 30),
      active = img.ColorRgb8(192, 35, 38),
      faint = img.ColorRgb8(214, 199, 191);
  img.fill(pic, color: paper);
  void line(int x, int y, int u, int v, {img.Color? c, int w = 4}) => img
      .drawLine(pic, x1: x, y1: y, x2: u, y2: v, color: c ?? ink, thickness: w);
  void label(int x, int y, String text) =>
      img.drawString(pic, text, x: x, y: y, font: img.arial48, color: ink);
  void valve(int x, int y) {
    line(x - 39, y - 24, x + 39, y + 24);
    line(x - 39, y + 24, x + 39, y - 24);
    for (final dx in [-39, 39]) {
      line(x + dx, y - 24, x + dx, y + 24);
    }
  }

  void arrow(int x, int y, int dir) {
    line(x - dir * 32, y - 17, x, y);
    line(x - dir * 32, y + 17, x, y);
  }

  label(120, 72, 'P&ID     CW-241');
  for (final (y, id, dn, dir, c) in [
    (306, '41', 80, 1, active),
    (570, '42', 40, -1, faint)
  ]) {
    line(106, y, 594, y, c: c, w: 5);
    line(676, y, 1170, y, c: c, w: 5);
    valve(635, y);
    arrow(932, y, dir);
    label(575, y - 113, 'V-$id');
    label(150, y - 56, 'DN $dn');
  }
  for (final x in [155, 460, 858, 1120]) {
    line(x, 693, x, 862, w: 3);
  }
  for (final y in [693, 773, 862]) {
    line(155, y, 1120, y, w: 3);
  }
  label(180, 704, 'CW');
  label(485, 704, 'WATER');
  label(882, 704, 'DN 300');
  label(180, 784, 'A');
  label(485, 784, 'AIR');
  label(882, 784, 'DN 200');
  for (final p in pic) {
    final factor = 1 - (((p.x - 370 + p.y * .20) / 230).clamp(0, 1) * .27);
    p.r = (p.r * factor).round();
    p.g = (p.g * factor).round();
    p.b = (p.b * factor).round();
  }

  return pic;
}

void main() {
  test(
      'the same tilted stroke must not be selectable twice next to the valve or flow arrow',
      () async {
    final raw = img.encodeJpg(
        img.copyRotate(target(),
            angle: 2, interpolation: img.Interpolation.linear),
        quality: 91);
    final d = readPidDrawing(raw);
    final parts = await readPidPhotographicParts(d, [], raw, 0);
    expect(parts.where((p) => p.info.kind == PidKind.valve), hasLength(2));
    final pipes = parts.where((p) => p.info.kind == PidKind.pipe).toList();
    expect(pipes.every((p) => p.y1 < 500 && p.y2 < 500), isTrue);
    for (final x in [125, 245, 390, 425, 570, 646, 701, 811, 867]) {
      for (final y in [250, 460]) {
        expect(
            pipes.where((p) => p.x1 < x && p.x2 > x && (p.y1 - y).abs() < 27),
            hasLength(1),
            reason: 'Only one stroke at $x near row $y');
      }
    }
    for (final upper in [true, false]) {
      final pipe = pipes.singleWhere((p) =>
          p.x1 < (upper ? 701 : 770) &&
          p.x2 > (upper ? 701 : 770) &&
          (p.y1 < 350) == upper);
      final mark = await readLocalPipeArrow(d, pipe, parts);
      expect(mark, isNotNull);
      expect(mark!.source, PidFlowSource.suggestion);
      expect(mark.forward, upper);
      expect(mark.visible, isFalse);
      expect(mark.evidence!.center.dx, closeTo(742, 10));
      expect(mark.evidence!.center.dy, closeTo(upper ? 264 : 470, 7));
    }
  });

  test(
      'a narrow paper gap keeps parallel colour traces individually selectable',
      () {
    for (final vertical in [true, false]) {
      final pic = img.Image(width: 410, height: 310);
      img.fill(pic, color: img.ColorRgb8(247, 247, 247));
      for (final pos in [91, 95]) {
        img.drawLine(pic,
            x1: vertical ? pos : 32,
            y1: vertical ? 32 : pos,
            x2: vertical ? pos : 270,
            y2: vertical ? 270 : pos,
            color: img.ColorRgb8(180, 45, 38),
            thickness: 2);
      }
      final d = readPidDrawing(img.encodePng(pic));
      final hits = d.traces.where((p) =>
          math.min(vertical ? p.y1 : p.x1, vertical ? p.y2 : p.x2) < 180 &&
          math.max(vertical ? p.y1 : p.x1, vertical ? p.y2 : p.x2) > 180);
      expect(hits, hasLength(2));
    }
  });

  test(
      'a shadowed P&ID has two valve bodies, two arrows and no pipes from the schedule',
      () async {
    final raw = img.encodePng(target());
    final drawing = readPidDrawing(raw);
    final parts = await readPidPhotographicParts(
        drawing,
        [
          PidNote('DN 80', const Rect.fromLTRB(120, 202, 229, 230)),
          PidNote('DN 40', const Rect.fromLTRB(120, 412, 229, 440)),
          PidNote('DN 300', const Rect.fromLTRB(708, 566, 823, 598)),
          PidNote('DN 200', const Rect.fromLTRB(708, 629, 823, 664)),
        ],
        raw,
        0);
    final valves = parts.where((p) => p.info.kind == PidKind.valve).toList();
    expect(valves, hasLength(2));
    for (final y in [245, 456]) {
      final point = Offset(508, y.toDouble());
      final valve = valves.singleWhere((p) => p.info.evidence!.contains(point));
      expect(valve.info.valveType, ValveType.unknown);
      expect(valve.info.source, PidSource.candidate);
      expect(valve.length, closeTo(62, 5));
      final row = parts
          .where((e) => e.info.kind == PidKind.pipe && (e.y1 - y).abs() < 4);
      expect(row, hasLength(3));
      expect(
          row.singleWhere((e) => e.x1 < 300).info.dn, y == 245 ? '80' : '40');
      expect(row.every((e) => e.info.flowMark == null), isTrue);
    }
    expect(parts.where((p) => p.info.kind == PidKind.pipe), hasLength(6));
    expect(parts.any((t) => ['300', '200'].contains(t.info.dn)), isFalse);
  });
  test('close up DN belongs only to a single parallel pipe next to the print',
      () {
    final raw = img.Image(width: 410, height: 270);
    img.fill(raw, color: img.ColorRgb8(252, 252, 252));
    const a = PipeTrace(12, 115, 380, 115, TraceInk.red),
        b = PipeTrace(12, 37, 380, 37, TraceInk.red),
        side = PipeTrace(241, 12, 241, 185, TraceInk.red);
    const area = Rect.fromLTWH(130, 56, 140, 40);
    List<PipeTrace> read(List<PipeTrace> parts, String text) =>
        interpretDrawing(PidDrawing(410, 270, img.encodePng(raw), parts),
            [PidNote(text, area)]);
    expect(read([a], 'DN 80').first.info.dn, '80');
    expect(read([side], 'DN 80').first.info.dn, isEmpty);
    expect(read([a, b], 'DN 80').every((p) => p.info.dn.isEmpty), isTrue);
    expect(read([a], 'DN 80 / DN 50').first.info.dn, isEmpty);
  });
  test('two nominal diameters in one annotation need review', () {
    final raw = img.Image(width: 260, height: 130);
    img.fill(raw, color: img.ColorRgb8(252, 252, 252));
    const a = PipeTrace(14, 86, 215, 86, TraceInk.red);
    final out = interpretDrawing(PidDrawing(260, 130, img.encodePng(raw), [a]),
        [PidNote('DN 80 / DN 50', const Rect.fromLTWH(25, 60, 159, 18))]).first;
    expect(out.info.dn, isEmpty);
    expect(out.info.dnOrigin, 'conflict');
  });
  test('nearby pipes stay separate when there is paper between them', () {
    final pic = img.Image(width: 230, height: 120);
    img.fill(pic, color: img.ColorRgb8(245, 245, 245));
    for (final y in [50, 54]) {
      img.drawLine(pic,
          x1: 10, x2: 212, y1: y, y2: y, color: img.ColorRgb8(196, 166, 166));
    }
    const a = PipeTrace(10, 50, 212, 50, TraceInk.red),
        b = PipeTrace(10, 54, 212, 54, TraceInk.red);
    expect(newPidPipeSpans(b, [a], fadedRaster: pic), [b]);
  });
  test('V alone or next to two distinct bodies never assigns a specific valve',
      () {
    final tag = PidNote('V-42', const Rect.fromLTWH(128, 74, 90, 35));
    const a = PipeTrace(
        130, 180, 210, 180, TraceInk.symbol, PidInfo(kind: PidKind.valve));
    const b = PipeTrace(
        135, 12, 215, 12, TraceInk.symbol, PidInfo(kind: PidKind.valve));
    expect(withValveTags([], [tag]), isEmpty);
    for (final source in PidSource.values.skip(1)) {
      final preserved =
          a.withInfo(PidInfo(kind: PidKind.valve, source: source));
      expect(withValveTags([preserved], [tag]).single.info.tag, isEmpty);
    }
    expect(
        withValveTags([a], [PidNote('V', tag.box)]).single.info.tag, isEmpty);
    expect(withValveTags([a], [tag, PidNote('V-41', tag.box)]).single.info.tag,
        isEmpty);
    expect(
        withValveTags([a, b], [tag]).every((p) => p.info.tag.isEmpty), isTrue);
    expect(withValveTags([a], [tag]).single.info.tag, 'V-42');
    expect(
        withValveTags(
                [a], [PidNote('V-42', tag.box.shift(const Offset(90, 0)))])
            .single
            .info
            .tag,
        isEmpty);
  });
}
