import 'package:image/image.dart' as img;
import 'package:cut_list_app/features/pid_model/pid_project.dart' show PidNote;
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_viewport.dart'
    show drawingRect;
import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'pid_reader_viewport_test.dart' show searchReader;

const firstBox = Rect.fromLTWH(155, 110, 150, 56);
const secondBox = Rect.fromLTWH(690, 415, 150, 56);
final upper = PidNote('L-27', firstBox);
final lower = PidNote('L-27', secondBox);

PipeTrace lineWithLabel(Rect? box) => PipeTrace(
    50,
    185,
    900,
    185,
    TraceInk.manual,
    PidInfo(
        tag: 'L-27',
        route: 'CW-731',
        source: PidSource.edited,
        dn: '40',
        dnOrigin: 'manual',
        userFluid: 'CW',
        evidence: box,
        flowMark: const PidPipeFlowMark(.94, true, PidFlowSource.user)));

Widget repeatView(PidDrawing drawing, {int turn = 0}) => Scaffold(
    appBar: AppBar(title: const Text('P&ID')),
    body: ListView(padding: const EdgeInsets.all(16), children: [
      PidPhotoReader(
          drawing: drawing,
          turns: turn,
          notes: [upper, lower],
          parts: drawing.traces,
          onNote: (_) {},
          onPart: (_) {},
          onUnknown: (_) {})
    ]));

const secondLine = PipeTrace(
    50,
    490,
    900,
    490,
    TraceInk.manual,
    PidInfo(
        tag: 'L-27',
        route: 'HR-802',
        source: PidSource.edited,
        dn: '80',
        dnOrigin: 'manual',
        userFluid: 'HR',
        evidence: secondBox,
        flowMark: PidPipeFlowMark(.07, false, PidFlowSource.user)));

void main() {
  testWidgets(
      'two confirmed branches keep independent data after zoom and rotation',
      (t) async {
    final bytes = img.encodePng(img.Image(width: 1500, height: 940));
    final first = lineWithLabel(firstBox);
    final drawing = PidDrawing(1500, 940, bytes, [secondLine, first]);
    expect(
        markAt(secondBox.center, [upper, lower], [first, secondLine], 2)?.part,
        same(secondLine));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(),
        child: MaterialApp(home: repeatView(drawing, turn: 1))));
    await t.pumpAndSettle();
    await searchReader(t, 'L-27');
    Offset? initial;
    for (final top in [true, false, true]) {
      final point = top ? const Offset(849, 185) : const Offset(110, 490);
      final box = top ? firstBox : secondBox;
      final image = t.renderObject<RenderBox>(find
          .descendant(
              of: find.byType(InteractiveViewer), matching: find.byType(Image))
          .first);
      final rect = drawingRect(image.size, drawing);
      final view = t.getRect(find.byType(InteractiveViewer));
      final origin = image.localToGlobal(rect.topLeft);
      initial ??= origin;
      expect((origin - initial).distance, lessThan(1.0));
      for (final p in [
        point,
        box.topLeft,
        box.bottomRight,
        const Offset(800, 558)
      ]) {
        expect(
            view.contains(image.localToGlobal(
                rect.topLeft + p * (rect.width / drawing.width))),
            isTrue,
            reason: '$p outside $view');
      }
      expect(find.text(top ? 'DN 40' : 'DN 80'), findsOneWidget);
      expect(find.textContaining(top ? 'CW-731' : 'HR-802'), findsOneWidget);
      expect(find.textContaining(top ? 'HR-802' : 'CW-731'), findsNothing);
      expect(find.textContaining(top ? 'w dół' : 'w górę'), findsOneWidget);
      expect(find.textContaining(top ? 'Kod medium · CW' : 'Kod medium · HR'),
          findsOneWidget);
      expect(find.byKey(const ValueKey('pid-repeated-label')), findsNothing);
      await t.tap(find.byTooltip(top ? 'Następny wynik' : 'Poprzedni wynik'));
      await t.pumpAndSettle();
    }
  });

  test('a second position with the same tag is not proof of a shared route',
      () {
    final confirmed = lineWithLabel(firstBox);
    for (final notes in [
      [upper, lower],
      [lower, upper]
    ]) {
      expect(markAt(firstBox.center, notes, [confirmed], 2)?.part,
          same(confirmed));
      expect(markAt(secondBox.center, notes, [confirmed], 2)?.part, isNull);
      for (final area in [null, const Rect.fromLTWH(0, 0, 1000, 620)]) {
        final ambiguous = lineWithLabel(area);
        for (final box in [firstBox, secondBox]) {
          expect(markAt(box.center, notes, [ambiguous], 2)?.part, isNull);
        }
      }
    }
    final noBox = lineWithLabel(null);
    expect(
        markAt(firstBox.center, [upper, PidNote(' l-27 ', firstBox)], [noBox],
                2)
            ?.part,
        same(noBox));
    expect(
        markAt(secondBox.center, [upper, PidNote(' l-27 ', secondBox)], [noBox],
                2)
            ?.part,
        isNull);
  });
  testWidgets(
      'a repeated label never inherits another position’s DN, fluid or direction in search',
      (t) async {
    final bytes = img.encodePng(img.Image(width: 1000, height: 620));
    final drawing = PidDrawing(1000, 620, bytes, [lineWithLabel(firstBox)]);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(),
        child: MaterialApp(home: repeatView(drawing))));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('pid-photo-search')));
    await t.pumpAndSettle();
    for (final q in ['DN40', 'CW-731', 'L-27']) {
      await t.enterText(find.byType(TextField), q);
      await t.pumpAndSettle();
      expect(find.byType(ListTile), findsNWidgets(q == 'L-27' ? 2 : 1),
          reason: q);
    }
    void bothArrowsVisible() {
      final image = t.renderObject<RenderBox>(find
          .descendant(
              of: find.byType(InteractiveViewer), matching: find.byType(Image))
          .first);
      final rect = drawingRect(image.size, drawing);
      final view = t.getRect(find.byType(InteractiveViewer));
      for (final point in [const Offset(849, 185), const Offset(110, 490)]) {
        final tip = image
            .localToGlobal(rect.topLeft + point * (rect.width / drawing.width));
        expect(view.contains(tip), isTrue, reason: '$point outside $view');
      }
    }

    await t.tap(find.byType(ListTile).first);
    await t.pumpAndSettle();
    expect(find.text('DN 40'), findsOneWidget);
    bothArrowsVisible();
    await t.tap(find.byTooltip('Następny wynik'));
    await t.pumpAndSettle();
    bothArrowsVisible();
    expect(find.text('DN 40'), findsNothing);
    expect(find.byKey(const ValueKey('pid-repeated-label')), findsOneWidget);
    expect(find.textContaining('CW-731'), findsNothing);
    expect(find.textContaining('Kod medium'), findsNothing);
    await t.tap(find.byTooltip('Poprzedni wynik'));
    await t.pumpAndSettle();
    expect(find.text('DN 40'), findsOneWidget);
  });
}
