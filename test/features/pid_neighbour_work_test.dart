import 'package:image/image.dart' as img;
import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_mesh.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_path_view.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_sheet_backup.dart';
import 'package:cut_list_app/features/pid_model/pid_work_log.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:flutter/material.dart';

import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_viewport.dart'
    show drawingRect;
import 'package:flutter_test/flutter_test.dart';
import 'pid_personal_title_test.dart' show seedDrawings, hit, keyOf;

const sheet = 'qa-dual-27';
const caption = 'L-27 · CW';
const top = PipeTrace(
    58,
    220,
    900,
    220,
    TraceInk.manual,
    PidInfo(
        tag: 'L-27',
        route: 'CW-731',
        source: PidSource.edited,
        dn: '40',
        dnOrigin: 'manual',
        userFluid: 'CW',
        evidence: Rect.fromLTWH(170, 150, 146, 52),
        flowMark: PidPipeFlowMark(.94, true, PidFlowSource.user)));
const bottom = PipeTrace(
    58,
    413,
    900,
    413,
    TraceInk.manual,
    PidInfo(
        tag: 'L-27',
        route: 'CW-732',
        source: PidSource.edited,
        dn: '40',
        dnOrigin: 'manual',
        userFluid: 'CW',
        evidence: Rect.fromLTWH(723, 343, 146, 52),
        flowMark: PidPipeFlowMark(.07, false, PidFlowSource.user)));

Future<PidProject> seedPair(LocalRecordOwner owner,
    {bool dense = false}) async {
  final pic = img.Image(width: 1500, height: 940);
  img.fill(pic, color: img.ColorRgb8(255, 255, 255));
  final parts = [top, bottom];
  final notes = <PidNote>[];
  void draw(PipeTrace p, img.Color ink) {
    final y = p.y1.round(), flow = p.info.flowMark!;
    final x = flow.position(Offset(p.x1, p.y1), Offset(p.x2, p.y2)).dx.round();
    void line(int a, int b, int c, int d) =>
        img.drawLine(pic, x1: a, y1: b, x2: c, y2: d, color: ink, thickness: 5);
    line(p.x1.round(), y, p.x2.round(), y);
    for (final dy in [-17, 17]) {
      line(x + (flow.forward ? -37 : 37), y + dy, x, y);
    }
    if (p.info.tag == '') return;
    final r = p.info.evidence!;
    img.drawString(pic, 'L-27',
        font: img.arial48, x: r.left.round(), y: r.top.round(), color: ink);
    img.drawString(pic, '${p.info.route} DN 40',
        font: img.arial48, x: 330, y: y + 9, color: ink);
    notes.add(PidNote('L-27', r));
  }

  draw(top, img.ColorRgb8(148, 39, 14));
  draw(bottom, img.ColorRgb8(5, 61, 125));
  if (dense) {
    for (final y in [70, 570, 740]) {
      for (final x in [80, 345, 610, 960]) {
        final pipe = PipeTrace(
            x.toDouble(),
            y.toDouble(),
            x + 175.0,
            y.toDouble(),
            TraceInk.manual,
            PidInfo(
                source: PidSource.edited,
                flowMark: PidPipeFlowMark(.53, y != 570, PidFlowSource.user)));
        parts.add(pipe);
        draw(pipe, img.ColorRgb8(92, 99, 102));
      }
    }
  }
  final drawing = PidDrawing(1500, 940, img.encodePng(pic), parts);
  final project = PidProject(sheet, caption, drawing, notes, 'image');
  await PidStore.put(project, owner);
  final log = PidWorkLog(sheet, owner);
  for (final p in [top, bottom]) {
    await log.write(PidWorkLog.partKey(p), 'L-27', PidWorkState.started,
        p == top ? 'QA A' : 'QA B',
        expected: null);
  }
  return project;
}

Widget tracePage(PidProject p, int turns) => PidPhotoPathView(
    drawing: p.drawing,
    initial: p.drawing.traces[1],
    parts: p.drawing.traces,
    industry: PidIndustry.general,
    radius: 1,
    bores: PidBoreScale.schematic,
    turns: turns,
    allowModel: false);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(seedDrawings);
  late PidProject p;
  late PidWorkLog log;
  setUp(() async {
    final owner = await LocalRecordOwner.capture();
    p = await seedPair(owner, dense: true);
    log = PidWorkLog(sheet, owner);
    final zip = PidSheetBackup.decode(
        (await PidSheetBackup.capture(sheet, owner)).encode(), owner);
    final db = await PidStore.db(owner);
    await db.delete('drawings', where: 'id=?', whereArgs: [sheet]);
    await zip.restore();
    p = (await PidStore.get(sheet, owner))!;
  });
  Future<void> start(WidgetTester t,
      {int turn = 0, List<PipeTrace>? parts}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 900);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(
            home: Scaffold(
                body: ListView(children: [
          PidPhotoReader(
              drawing: p.drawing,
              notes: p.notes,
              parts: parts ?? p.drawing.traces,
              work: log,
              turns: turn,
              onNote: (_) {},
              onPart: (_) {},
              onUnknown: (_) {})
        ])))));
    await t.pumpAndSettle();
  }

  testWidgets(
      'same tag, medium and DN still identify both routes before choosing',
      (t) async {
    await start(t);
    await hit(t, keyOf('pid-photo-search'));
    await t.enterText(find.byType(TextField), 'L27');
    await t.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'L-27'), findsNWidgets(2));
    expect(find.textContaining('CW-731'), findsOneWidget);
    expect(find.textContaining('CW-732'), findsOneWidget);
    await hit(t, find.textContaining('CW-732'));
    expect(find.text('QA B'), findsOneWidget);
    expect(find.text('QA A'), findsNothing);
  });
  testWidgets(
      'line IDs survive the work list and selected export, notes stay private',
      (t) async {
    await start(t);
    await hit(t, keyOf('pid-work-list'));
    expect(find.textContaining('CW-731'), findsOneWidget);
    expect(find.textContaining('CW-732'), findsOneWidget);
    await hit(t, keyOf('pid-work-export'));
    await hit(t,
        find.byKey(ValueKey(('pid-export-row', PidWorkLog.partKey(bottom)))));
    await hit(t, keyOf('pid-export-next'));
    expect(find.textContaining('CW-732'), findsOneWidget);
    expect(find.textContaining('CW-731'), findsNothing);
    expect(find.textContaining('QA B'), findsNothing);
  });
  testWidgets('trace keeps the selected line beside the shared tag', (t) async {
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: MaterialApp(home: tracePage(p, 3))));
    await t.pumpAndSettle();
    expect(find.text('Linia CW-732'), findsOneWidget);
    expect(find.textContaining('CW-731'), findsNothing);
    expect(find.textContaining('L-27'), findsOneWidget);
    expect(bottom.info.lineContext('cw-732', true), isNull);
  });
  for (final flag in ['localRoute', 'routeConflict']) {
    testWidgets('a $flag never looks like a printed line number', (t) async {
      final altered =
          bottom.withInfo(PidInfo.read({...bottom.info.toJson(), flag: true}));
      await start(t, parts: [top, altered]);
      await hit(t, keyOf('pid-photo-search'));
      await t.enterText(find.byType(TextField), 'L27');
      await t.pumpAndSettle();
      expect(find.textContaining('CW-731'), findsOneWidget);
      expect(find.textContaining('Linia CW-732'), findsNothing);
      await hit(t, find.widgetWithText(ListTile, 'L-27').last);
      expect(find.text('Linia · CW-732'), findsNothing);
      expect(find.textContaining('nr w aplikacji CW-732'),
          flag == 'localRoute' ? findsOneWidget : findsNothing);
    });
  }
  for (final turn in [0, 1, 2, 3]) {
    testWidgets(
        'opening a job keeps its arrow and the printed label visible at turn $turn',
        (t) async {
      await start(t, turn: turn);
      await hit(t, keyOf('pid-work-list'));
      await hit(
          t, find.byKey(ValueKey(('work-entry', PidWorkLog.partKey(bottom)))));
      expect(find.text('QA B'), findsOneWidget);
      final image = t.renderObject<RenderBox>(find
          .descendant(
              of: find.byType(InteractiveViewer), matching: find.byType(Image))
          .first);
      final rect = drawingRect(image.size, p.drawing);
      final viewport = t.getRect(find.byType(InteractiveViewer));
      final badge = t.getRect(find.text('Rurociąg · DN 40')).inflate(5);
      final neighbour = image.localToGlobal(rect.topLeft +
          const Offset(490, 220) * (rect.width / p.drawing.width));
      if (viewport.contains(neighbour)) {
        expect(badge.contains(neighbour), isFalse,
            reason: 'badge hides CW-731');
      }
      for (final point in [
        const Offset(117, 413),
        bottom.info.evidence!.topLeft,
        bottom.info.evidence!.bottomRight
      ]) {
        final pos = image.localToGlobal(
            rect.topLeft + point * (rect.width / p.drawing.width));
        expect(viewport.contains(pos), isTrue,
            reason: '$point outside $viewport at $pos');
      }
    });
  }
}
