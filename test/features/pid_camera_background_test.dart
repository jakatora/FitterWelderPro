import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

// An unrelated coloured edge in a dim photo can look like a process line.
PidDrawing capture(img.Color ground) {
  final frame = img.Image(width: 360, height: 260);
  img.fill(frame, color: ground);
  img.drawLine(frame,
      x1: 40,
      y1: 130,
      x2: 270,
      y2: 130,
      color: img.ColorRgb8(246, 46, 46),
      thickness: 3);
  return readPidDrawing(img.encodePng(frame));
}

void main() {
  testWidgets('a photo without labels still lets the fitter inspect a point',
      (t) async {
    final frame = capture(img.ColorRgb8(103, 76, 45));
    final hits = <Object>[];
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: MaterialApp(
            home: Scaffold(
                body: ListView(children: [
          PidPhotoReader(
              drawing: frame,
              parts: frame.traces,
              notes: const [],
              onNote: hits.add,
              onPart: hits.add,
              onUnknown: hits.add)
        ])))));
    await t.pumpAndSettle();
    expect(find.textContaining('No markings detected.'), findsOneWidget);
    await t.tap(find.byType(InteractiveViewer).first);
    await t.pumpAndSettle();
    expect(find.textContaining('No markings detected.'), findsNothing);
    expect(hits, isEmpty);
    final manual = find.text('Mark on drawing');
    await t.ensureVisible(manual);
    await t.pumpAndSettle();
    await t.tap(manual);
    expect(hits.single, isA<Offset>());
  });
  test(
      'a dark coloured background needs evidence before numbering an edge as a pipe',
      () {
    final frame = capture(img.ColorRgb8(103, 76, 45));
    expect(frame.traces, isEmpty);
    expect(frame.unconfirmedLines, isNotEmpty);
    expect(interpretDrawing(frame, []), isEmpty);
    expect(
        interpretDrawing(
                frame, [PidNote('A', const Rect.fromLTWH(103, 108, 52, 16))])
            .where((p) => p.ink != TraceInk.symbol),
        isEmpty);
    expect(
        interpretDrawing(
                frame, [PidNote('DN 40', const Rect.fromLTWH(103, 12, 52, 16))])
            .where((p) => p.ink != TraceInk.symbol),
        isEmpty);
    final checked = interpretDrawing(
        frame, [PidNote('DN 40', const Rect.fromLTWH(103, 108, 52, 16))]);
    expect(checked, hasLength(1));
    expect(checked.single.info.dn, '40');
  });
  test('keep coloured strokes on white, warm paper and grey copies', () {
    for (final ground in [
      img.ColorRgb8(255, 255, 255),
      img.ColorRgb8(246, 222, 193),
      img.ColorRgb8(135, 135, 135)
    ]) {
      expect(capture(ground).traces, isNotEmpty);
    }
  });
}
