import 'package:cut_list_app/features/pid_model/pid_info.dart';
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

void main() {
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
