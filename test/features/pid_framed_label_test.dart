import 'dart:io';
import 'dart:ui';

import 'package:cut_list_app/features/pid_model/pid_dexpi.dart';
import 'package:cut_list_app/features/pid_model/pid_dexpi_render.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('opis DN zaworu i obszar dotyku mieszczą się w źródłowej ramce',
      () async {
    final xml =
        File('test/fixtures/dexpi_c01/C01V04-VER.EX01.xml').readAsBytesSync();
    final sheet = readDexpiSheet((xml, 'C01.xml'));
    const caption = 'DN = 25/50';
    final anchor = sheet.labels.singleWhere((t) => t.text == caption).at;
    final boxes = sheet.strokes
        .where((s) => s.points.length == 5 && s.points.first == s.points.last)
        .map((s) => Rect.fromPoints(s.points[0], s.points[2]))
        .where((r) => r.contains(anchor))
        .toList()
      ..sort((a, b) => (a.width * a.height).compareTo(b.width * b.height));
    final frame = boxes.first;
    final result = await renderPidXmlSheet(sheet);
    final note = result.notes.singleWhere((n) => n.text == caption);
    expect(note.box.left, closeTo(anchor.dx, .01));
    expect(frame.right - note.box.right,
        greaterThanOrEqualTo(note.box.left - frame.left - .01));
  });
}
