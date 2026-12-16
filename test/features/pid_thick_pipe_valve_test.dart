import 'dart:ui';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('preserve undashed OCR text only beside a single matching valve body',
      () {
    final tag = PidNote('V41', const Rect.fromLTRB(348, 349, 401, 369));
    const a = PipeTrace(
        360, 412, 402.4, 412, TraceInk.symbol, PidInfo(kind: PidKind.valve));
    const b = PipeTrace(
        360, 310, 402.4, 310, TraceInk.symbol, PidInfo(kind: PidKind.valve));
    final found = withValveTags([a], [tag]).single;
    expect(found.info.tag, 'V41');
    expect(found.info.original, 'V41');
    expect(found.info.source, PidSource.candidate);
    expect(
        withValveTags([a, b], [tag]).every((p) => p.info.tag.isEmpty), isTrue);
    for (final text in ['V', 'V4I', 'V-', 'V41A']) {
      expect(withValveTags([a], [PidNote(text, tag.box)]).single.info.tag,
          isEmpty);
    }
    expect(withValveTags([a], [tag, PidNote('V-42', tag.box)]).single.info.tag,
        isEmpty);
    expect(
        withValveTags([a], [PidNote('V41', tag.box.shift(const Offset(20, 0)))])
            .single
            .info
            .tag,
        isEmpty);
    expect(
        withValveTags([
          a.withInfo(
              const PidInfo(kind: PidKind.valve, source: PidSource.reviewed))
        ], [
          tag
        ]).single.info.tag,
        isEmpty);
  });

  for (final thickness in [3, 6, 8, 24, 0]) {
    test('valve with line width $thickness on grey paper', () {
      final image = img.Image(width: 240, height: 140);
      img.fill(image, color: img.ColorRgb8(171, 171, 171));
      final black = img.ColorRgb8(26, 26, 26);
      final pipe = img.ColorRgb8(130, 46, 39);
      void stroke(int x, int y, int u, int v, int width, img.Color ink) {
        img.drawLine(image,
            x1: x, y1: y, x2: u, y2: v, thickness: width, color: ink);
      }

      if (thickness > 0) {
        stroke(15, 70, 92, 70, thickness, pipe);
        stroke(148, 70, 225, 70, thickness, pipe);
      } else {
        for (final y in [53, 70, 87]) {
          stroke(15, y, 225, y, 6, pipe);
        }
      }
      stroke(92, 53, 148, 87, 3, black);
      stroke(92, 87, 148, 53, 3, black);
      for (final x in [92, 148]) {
        stroke(x, 53, x, 87, 3, black);
      }
      final hits = readRasterValveSymbols((img.encodePng(image), 240, 140, 0));
      if (thickness == 24 || thickness == 0) {
        expect(hits, isEmpty,
            reason:
                'A thick band or repeating rails cannot establish pipe ports');
        return;
      }
      expect(hits, hasLength(1));
      expect(hits.single.info.kind, PidKind.valve);
      expect(hits.single.info.source, PidSource.candidate);
      expect(hits.single.info.dn, isEmpty);
      expect(hits.single.info.evidence!.center.dx, closeTo(120, 2));
    });
  }
}
