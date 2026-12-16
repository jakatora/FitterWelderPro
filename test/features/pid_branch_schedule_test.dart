import 'dart:convert';
import 'dart:ui';
import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_printed_arrow.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'pid_camera_sheet_test.dart' show target;

void main() {
  for (final angle in [0, 2]) {
    test(
        'a branch beside the legend keeps its own arrow and no schedule DN at $angle degrees',
        () async {
      final page = target();
      final ink = img.ColorRgb8(20, 25, 30);
      final liquid = img.ColorRgb8(156, 143, 138);
      void line(int x, int y, int u, int v, img.Color c, int w) => img
          .drawLine(page, x1: x, y1: y, x2: u, y2: v, color: c, thickness: w);
      line(1150, 570, 1150, 877, liquid, 5);
      line(1133, 734, 1150, 766, ink, 4);
      line(1167, 734, 1150, 766, ink, 4);

      final raw = angle == 0
          ? img.encodePng(page)
          : img.encodeJpg(
              img.copyRotate(page,
                  angle: angle, interpolation: img.Interpolation.linear),
              quality: 91);
      final d = readPidDrawing(raw);

      final parts = await readPidPhotographicParts(
          d,
          [
            PidNote(
                'DN 300',
                angle == 0
                    ? const Rect.fromLTRB(708, 566, 823, 598)
                    : const Rect.fromLTRB(696, 580, 815, 615)),
            PidNote(
                'DN 200',
                angle == 0
                    ? const Rect.fromLTRB(708, 629, 823, 664)
                    : const Rect.fromLTRB(693, 643, 813, 681)),
          ],
          raw,
          0);
      final pipes = parts.where((p) => p.info.kind == PidKind.pipe);
      expect(pipes.any((p) => p.y1 > 530 && p.x1 < 890), isFalse,
          reason: 'Table borders must not become pipes');
      for (final p in pipes) {
        expect(p.info.dn, isEmpty,
            reason: 'No line size label was supplied outside the legend');
      }
      final branch =
          pipes.singleWhere((p) => p.x1 > 890 && p.y1 < 515 && p.y2 > 590);
      final mark = (await readLocalPipeArrow(d, branch, parts))!;
      expect(mark.source, PidFlowSource.suggestion);
      expect(mark.visible, isFalse);
      expect(mark.evidence!.center.dx, closeTo(angle == 0 ? 920 : 903, 5));
      expect(mark.evidence!.center.dy, closeTo(angle == 0 ? 610 : 625, 5));
      final stored = branch.toJson()
        ..['flowMark'] = {...mark.json(), 'source': PidFlowSource.drawing.name};
      final reopened = PipeTrace.read(jsonDecode(jsonEncode(stored)));
      final confirmed = reopened.info.flowMark!;
      expect(confirmed.visible, isTrue);
      expect(confirmed.evidence, mark.evidence);
      final a = Offset(reopened.x1, reopened.y1),
          b = Offset(reopened.x2, reopened.y2);
      expect([
        for (var i = 0; i < 4; i++) confirmed.direction(a, b, false, turns: i)
      ], [
        'down',
        'left',
        'up',
        'right'
      ]);
      expect(pipes.where((p) => p.info.flowMark?.visible == true), isEmpty);
    });
  }
}
