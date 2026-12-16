import 'package:image/image.dart' as img;
import 'package:cut_list_app/features/pid_model/pid_project.dart' show PidNote;
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_viewport.dart'
    show drawingRect;
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import '../support/workshop_fonts.dart';
import 'package:cut_list_app/theme/app_theme.dart';
import 'pid_reader_viewport_test.dart' show searchReader;

PidDrawing arrowFixture({bool dense = false}) {
  final pic = img.Image(width: 1000, height: 620);
  img.fill(pic, color: img.ColorRgb8(246, 246, 242));
  final ink = img.ColorRgb8(18, 36, 55);
  void line(int x, int y, int u, int v) =>
      img.drawLine(pic, x1: x, y1: y, x2: u, y2: v, color: ink, thickness: 4);
  line(72, 282, 920, 282);
  line(876, 264, 920, 282);
  line(876, 300, 920, 282);
  img.drawString(pic, 'WATER DN 40',
      font: img.arial48, x: 251, y: 181, color: ink);
  img.drawString(pic, 'CW-731', font: img.arial48, x: 630, y: 320, color: ink);
  img.drawString(pic, 'PUMP 26', font: img.arial48, x: 40, y: 35, color: ink);
  const pipe = PipeTrace(
      72,
      282,
      920,
      282,
      TraceInk.manual,
      PidInfo(
          tag: 'CW-731',
          route: 'CW-731',
          dn: '40',
          dnOrigin: 'manual',
          userFluid: 'CW',
          source: PidSource.edited,
          flowMark: PidPipeFlowMark(.97, true, PidFlowSource.user)));
  final traces = [pipe];
  if (dense) {
    for (final y in [20, 580]) {
      for (final x in [110, 360, 610, 870]) {
        final sign = y == 20 ? 1 : -1;
        final start = x - 78 * sign;
        line(start, y, x, y);
        line(x - 25 * sign, y - 14, x, y);
        line(x - 25 * sign, y + 14, x, y);
        traces.add(PipeTrace(
            start.toDouble(),
            y.toDouble(),
            x.toDouble(),
            y.toDouble(),
            TraceInk.manual,
            const PidInfo(
                flowMark: PidPipeFlowMark(1, true, PidFlowSource.user))));
      }
    }
  }
  return PidDrawing(1000, 620, img.encodePng(pic), traces);
}

Widget arrowView(int turns, PidDrawing drawing) => Scaffold(
    appBar: AppBar(title: const Text('P&ID')),
    body: ListView(padding: const EdgeInsets.all(16), children: [
      PidPhotoReader(
          drawing: drawing,
          turns: turns,
          parts: drawing.traces,
          notes: [
            PidNote('CW-731', const Rect.fromLTRB(630, 320, 804, 368)),
            PidNote('PUMP 26', const Rect.fromLTRB(40, 35, 241, 83)),
            PidNote('WATER DN 40', const Rect.fromLTRB(251, 181, 566, 229)),
          ],
          onPart: (_) {},
          onNote: (_) {},
          onUnknown: (_) {})
    ]));
void main() {
  setUpAll(loadWorkshopFonts);
  testWidgets(
      'large pipe badge leaves an unrecognised schedule readable on a small landscape sheet',
      (t) async {
    final pic = img.Image(width: 1024, height: 784);
    img.fill(pic, color: img.ColorRgb8(245, 245, 245));
    img.drawString(pic, 'AIR',
        x: 370, y: 639, font: img.arial48, color: img.ColorRgb8(20, 25, 30));
    const pipe = PipeTrace(94, 448, 305, 454, TraceInk.ochre,
        PidInfo(dn: '40', dnOrigin: 'label'));
    final drawing = PidDrawing(1024, 784, img.encodePng(pic), [pipe]);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 710);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            theme: ThemeData(fontFamily: kWorkshopFontFamily),
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(1.5)),
                child: child!),
            home: Scaffold(
                body: ListView(padding: const EdgeInsets.all(12), children: [
              PidPhotoReader(
                  drawing: drawing,
                  turns: 0,
                  parts: [pipe],
                  notes: [
                    PidNote(
                        'P&ID CW-241', const Rect.fromLTRB(96, 60, 395, 102)),
                    PidNote('DN 200', const Rect.fromLTRB(695, 637, 820, 679)),
                  ],
                  onPart: (_) {},
                  onNote: (_) {},
                  onUnknown: (_) {})
            ])))));
    await t.pumpAndSettle();
    final viewport = t.getRect(find.byType(InteractiveViewer));
    final sheet = drawingRect(viewport.size, drawing).shift(viewport.topLeft);
    Offset at(Offset p) => sheet.topLeft + p * (sheet.width / 1024);
    await t.tapAt(at(const Offset(245, 453)));
    await t.pumpAndSettle();
    final badge = t.getRect(find.text('Rurociąg · DN 40')).inflate(5);
    expect(
        badge.overlaps(Rect.fromPoints(
            at(const Offset(370, 639)), at(const Offset(460, 682)))),
        false);
    expect(find.text('DN 40'), findsOneWidget);
  });
  for (final width in [320.0, 840.0]) {
    testWidgets(
        'a pipe without a tag leaves the sheet ID and schedule visible at $width',
        (t) async {
      final pic = img.Image(width: 768, height: 1024);
      img.fill(pic, color: img.ColorRgb8(246, 246, 242));
      const pipe = PipeTrace(115, 608, 626, 608, TraceInk.ochre,
          PidInfo(dn: '40', dnOrigin: 'label'));
      final drawing = PidDrawing(768, 1024, img.encodePng(pic), [pipe]);
      final notes = [
        PidNote('P&ID CW-241', const Rect.fromLTRB(132, 80, 496, 118)),
        PidNote('AIR', const Rect.fromLTRB(500, 837, 657, 876)),
        PidNote('A', const Rect.fromLTRB(192, 838, 224, 877)),
      ];
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(width, 960);
      addTearDown(t.view.reset);
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child: MaterialApp(
              theme: ThemeData(fontFamily: kWorkshopFontFamily),
              builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(1.5)),
                  child: child!),
              home: Scaffold(
                  body: ListView(padding: const EdgeInsets.all(12), children: [
                PidPhotoReader(
                    drawing: drawing,
                    turns: 0,
                    parts: [pipe],
                    notes: notes,
                    onPart: (_) {},
                    onNote: (_) {},
                    onUnknown: (_) {})
              ])))));
      await t.pumpAndSettle();
      final viewport = t.getRect(find.byType(InteractiveViewer));
      final sheet = drawingRect(viewport.size, drawing).shift(viewport.topLeft);
      Offset at(Offset p) => sheet.topLeft + p * (sheet.width / 768);
      await t.tapAt(at(const Offset(430, 608)));
      await t.pumpAndSettle();
      final badge = t.getRect(find.text('Rurociąg · DN 40')).inflate(5);
      for (final n in notes) {
        expect(
            badge.overlaps(
                Rect.fromPoints(at(n.box.topLeft), at(n.box.bottomRight))),
            false,
            reason: n.text);
      }
      if (width > 800) {
        expect(viewport.contains(badge.center), true);
        expect(sheet.overlaps(badge), false);
      }
      expect(find.text('DN 40'), findsOneWidget);
    });
  }
  final drawing = arrowFixture();
  for (final turns in [0, 1, 2, 3]) {
    testWidgets(
        'a dense sheet keeps neighbouring flow arrows free, turn $turns',
        (t) async {
      final drawing = arrowFixture(dense: true);
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 710);
      addTearDown(t.view.reset);
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child: MaterialApp(
              theme: ThemeData(fontFamily: kWorkshopFontFamily),
              builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(1.5)),
                  child: child!),
              home: arrowView(turns, drawing))));
      await t.pumpAndSettle();
      await searchReader(t, 'DN40');
      final imgBox = t.renderObject<RenderBox>(find
          .descendant(
              of: find.byType(InteractiveViewer), matching: find.byType(Image))
          .first);
      final rect = drawingRect(imgBox.size, drawing);
      final badge = t.getRect(find.text('Rurociąg · DN 40')).inflate(8);
      final tag = imgBox.localToGlobal(
          rect.topLeft + const Offset(716, 344) * (rect.width / drawing.width));
      expect(badge.contains(tag), false, reason: '$badge hides CW-731 at $tag');
      if (turns.isEven) {
        expect(t.getRect(find.byType(InteractiveViewer)).contains(badge.center),
            true);
      }
      expect(find.text('Rurociąg'), findsOneWidget);
      expect(find.textContaining('Kierunek na arkuszu'), findsOneWidget);
      for (final pipe in drawing.traces.skip(1)) {
        final tip = imgBox.localToGlobal(rect.topLeft +
            Offset(pipe.x2, pipe.y2) * (rect.width / drawing.width));
        expect(badge.contains(tip), false,
            reason: '$badge hides adjacent tip $tip');
      }
    });
  }
  for (final turns in [3, 1, 0, 2]) {
    testWidgets(
        'a pipe label leaves the confirmed direction clear at $turns quarter turns',
        (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 640);
      addTearDown(t.view.reset);
      await t.pumpWidget(AppLanguageScope(
          controller: AppLanguageController(AppLanguage.pl),
          child: MaterialApp(
              theme: ThemeData(fontFamily: kWorkshopFontFamily),
              home: arrowView(turns, drawing))));
      await t.pumpAndSettle();
      await searchReader(t, 'DN40');
      final imgBox = t.renderObject<RenderBox>(find
          .descendant(
              of: find.byType(InteractiveViewer), matching: find.byType(Image))
          .first);
      final rect = drawingRect(imgBox.size, drawing);
      final arrow = imgBox.localToGlobal(
          rect.topLeft + const Offset(895, 282) * (rect.width / drawing.width));
      final badge = t.getRect(find.text('Rurociąg · DN 40')).inflate(8);
      expect(t.getRect(find.byType(InteractiveViewer)).contains(arrow), true);
      expect(badge.contains(arrow), false, reason: '$badge hides $arrow');
      final pump = imgBox.localToGlobal(
          rect.topLeft + const Offset(127, 59) * (rect.width / drawing.width));
      expect(badge.contains(pump), false,
          reason: '$badge hides PUMP 26 at $pump');
    });
  }
}
