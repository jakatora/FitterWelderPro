import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_focus_scan.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';
import 'package:cut_list_app/features/pid_model/pid_printed_arrow.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:ui' show Rect;
import 'package:image/image.dart' as img;

// Slight loss of chroma near the black tip, like a camera JPEG in shadow.
PidDrawing photo({int turns = 0, String obstacle = ''}) {
  final page = img.Image(width: 260, height: 300);
  final paper = img.ColorRgb8(172, 172, 172);
  final pipe = img.ColorRgb8(151, 140, 135);
  final faded = img.ColorRgb8(148, 141, 135);
  final black = img.ColorRgb8(28, 27, 29);
  img.fill(page, color: paper);
  void line(int x, int y, int endX, int endY, img.Color color, int width) =>
      img.drawLine(page,
          x1: x, y1: y, x2: endX, y2: endY, color: color, thickness: width);
  line(130, 23, 130, 268, pipe, 3);
  line(130, 132, 130, 157, faded, 3);
  if (obstacle != 'no arrow') {
    for (final dx in [-10, 10]) {
      line(130 + dx, 135, 130, 154, black, 2);
    }
  }
  if (obstacle == 'paper') line(123, 134, 137, 134, paper, 2);
  if (obstacle == 'crossing') line(60, 137, 202, 137, pipe, 3);
  if (obstacle == 'tee') line(130, 134, 220, 134, black, 2);
  if (obstacle == 'parallel') line(136, 25, 136, 265, pipe, 2);
  if (obstacle == 'rim') {
    // At the outer ends the faded detector reports red, but overlaps
    // almost the entire ochre centreline in each direction.
    final rim = img.ColorRgb8(148, 141, 138);
    line(130, 23, 130, 33, rim, 3);
    line(130, 258, 130, 268, rim, 3);
  }
  final rotated = img.copyRotate(page, angle: turns * 90);
  return readPidDrawing(img.encodePng(rotated));
}

// A faint shaft, with different chroma on adjacent rows. Both rows
// belong to the same stroke. The black tip interrupts the colour mask.
PidDrawing paleShaft({int turns = 0, String obstacle = ''}) {
  final page = img.Image(width: 300, height: 164);
  final paper = img.ColorRgb8(172, 172, 172);
  final black = img.ColorRgb8(29, 30, 29);
  img.fill(page, color: paper);
  for (var x = 20; x < 280; x++) {
    final right = x >= 154;
    final change = right && obstacle == 'ink';
    page.setPixelRgb(x, 81, change ? 144 : 153, 146, change ? 129 : 142);
    page.setPixelRgb(x, 82, change ? 144 : 151, 141, change ? 126 : 136);
    page.setPixelRgb(x, 83, 142, 143, 136);
    if (x >= 147 && x <= 157) {
      for (var y = 81; y <= 83; y++) {
        page.setPixelRgb(x, y, 146, 146, 146);
      }
    }
  }
  if (obstacle != 'no tip') {
    for (final dy in [-9, 9]) {
      img.drawLine(page,
          x1: 148, y1: 82, x2: 159, y2: 82 + dy, color: black, thickness: 2);
    }
  }
  if (obstacle == 'gap') {
    img.drawLine(page, x1: 155, y1: 80, x2: 155, y2: 84, color: paper);
  }
  if (obstacle == 'cross') {
    img.drawLine(page,
        x1: 154,
        y1: 32,
        x2: 154,
        y2: 130,
        color: img.ColorRgb8(200, 88, 77),
        thickness: 3);
  }
  final raster = img.copyRotate(page, angle: turns * 90);
  return PidDrawing(
      raster.width, raster.height, img.encodePng(raster), const []);
}

void main() {
  test('an old pair of checked pipes does not gain a third pipe at the arrow',
      () {
    const checked = [
      PipeTrace(
          20,
          82,
          146,
          82,
          TraceInk.manual,
          PidInfo(
              source: PidSource.reviewed,
              dn: '40',
              userFluid: 'CW',
              flowMark: PidPipeFlowMark(.2, true, PidFlowSource.user))),
      PipeTrace(
          158,
          82,
          279,
          82,
          TraceInk.ochre,
          PidInfo(
              source: PidSource.reviewed,
              dn: '25',
              userFluid: 'A',
              flowMark: PidPipeFlowMark(.3, false, PidFlowSource.user))),
    ];
    const found = [PipeTrace(20, 82, 279, 82, TraceInk.ochre)];
    final page = paleShaft();
    expect(newPidSheetParts(found, checked, preview: page.preview), isEmpty);
    expect(checked.first.info.flowMark!.forward, isTrue);
    expect(checked.last.info.flowMark!.forward, isFalse);
    final actualGap = newPidSheetParts(found, checked,
        preview: paleShaft(obstacle: 'no tip').preview);
    expect(actualGap.single.length, closeTo(12, .01));
    expect(
        newPidSheetParts(found, [checked.first], preview: page.preview)
            .single
            .length,
        closeTo(133, .01));
  });
  for (final q in [0, 1, 2, 3]) {
    test(
        'an arrow on one faint photographed line is offered only once, turn $q',
        () async {
      final sheet = paleShaft(turns: q);
      final parts = interpretDrawing(sheet, []);
      final runs = parts.where((p) => p.info.kind == PidKind.pipe);
      expect(runs, hasLength(1),
          reason: runs.map((p) => '${p.toJson()["line"]} ${p.ink}').join(' '));
      expect(runs.single.length, closeTo(259, 2));
      expect(runs.single.info.flowMark, isNull);
      expect(runs.single.info.dn, isEmpty);
      expect(runs.single.info.userFluid, isEmpty);
      final mark = await readLocalPipeArrow(sheet, runs.single, parts);
      expect(mark?.source, PidFlowSource.suggestion);
      expect(mark?.forward, q == 2 || q == 3);
      expect(mark?.fraction, closeTo(.5, .05));
    });
  }
  for (final reason in ['gap', 'ink', 'no tip', 'cross', 'tag']) {
    test('preserve separate faint sections near a $reason', () {
      final sheet = paleShaft(obstacle: reason);
      final runs = interpretDrawing(sheet, [
        if (reason == 'tag')
          PidNote('V-42', const Rect.fromLTRB(146, 78, 162, 94))
      ]).where((p) => p.info.kind == PidKind.pipe && (p.x2 - p.x1).abs() > 75);
      expect(runs.where((p) => p.x1 < 90 && p.x2 > 190), isEmpty);
      expect(runs.any((p) => p.x1 < 70), isTrue);
      expect(runs.any((p) => p.x2 > 210), isTrue);
    });
  }

  for (var turns = 0; turns < 4; turns++) {
    test('continuous faded run around the printed tip, quarter turns $turns',
        () async {
      final d = photo(turns: turns);
      final pipes = interpretDrawing(
              d,
              turns == 0
                  ? [PidNote('V', const Rect.fromLTRB(120, 134, 140, 155))]
                  : [])
          .where((p) => p.info.kind == PidKind.pipe);
      expect(pipes, hasLength(1));
      final p = pipes.single;
      expect(p.length, closeTo(245, 3));
      expect(p.info.flowMark, isNull);
      expect(p.info.dn, isEmpty);
      expect(p.info.userFluid, isEmpty);
      expect(p.info.source, PidSource.candidate);
      final mark = await readLocalPipeArrow(d, p, [p]);
      expect(mark?.source, PidFlowSource.suggestion);
      expect(mark?.visible, false);
      expect(mark?.forward, turns == 0 || turns == 3);
    });
  }
  test('faint extensions are part of the same selectable pipe', () {
    final parts = interpretDrawing(photo(obstacle: 'rim'), []);
    final pipes = parts.where((p) => p.info.kind == PidKind.pipe);
    expect(pipes, hasLength(1),
        reason: pipes.map((p) => p.toJson()['line']).toString());
    final line = pipes.single;
    expect(line.y1, closeTo(23, 2));
    expect(line.y2, closeTo(268, 2));
  });

  test('a printed tag over the tip blocks automatic joining', () {
    final parts = interpretDrawing(
        photo(), [PidNote('V-15', const Rect.fromLTRB(120, 134, 140, 155))]);
    expect(parts.where((p) => p.y1 < 110 && p.y2 > 180), isEmpty);
  });

  test('an existing manual choice cannot be extended through another line', () {
    final d = photo();
    final selected = d.traces.first
        .withInfo(const PidInfo(source: PidSource.reviewed, dn: '80'));
    final parts = interpretDrawing(
        PidDrawing(
            d.width, d.height, d.preview, [selected, ...d.traces.skip(1)]),
        []);
    expect(parts.where((p) => p.y1 < 110 && p.y2 > 180), isEmpty);
    expect(
        parts.where((p) => p.info.source == PidSource.reviewed).single.length,
        selected.length);
  });
  for (final obstacle in ['paper', 'no arrow', 'crossing', 'tee', 'parallel']) {
    test('do not span a split near $obstacle', () {
      final d = photo(obstacle: obstacle);
      final pipes = interpretDrawing(d, [])
          .where((p) => p.info.kind == PidKind.pipe && (p.x1 - 130).abs() <= 2);
      expect(pipes.where((p) => p.y1 < 110 && p.y2 > 180), isEmpty);
      expect(pipes.any((p) => p.y1 < 70), isTrue);
      expect(pipes.any((p) => p.y2 > 225), isTrue);
    });
  }
}
