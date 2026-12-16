import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_connection_view.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_verification.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'pid_personal_title_test.dart' show seedDrawings;
import 'pid_branch_choice_test.dart' show branch, cross;

const portCenter = Offset(420, 315);
const portBox = Rect.fromLTWH(389, 274, 64, 59);
const west = PipeTrace(
    74,
    315,
    420,
    315,
    TraceInk.manual,
    PidInfo(
        tag: 'CW-01',
        route: 'W-731',
        source: PidSource.edited,
        dn: '40',
        dnOrigin: 'manual',
        userFluid: 'CW',
        flowMark: PidPipeFlowMark(.68, true, PidFlowSource.drawing)));
const east = PipeTrace(
    420,
    315,
    766,
    315,
    TraceInk.manual,
    PidInfo(
        tag: 'CW-01',
        route: 'W-732',
        source: PidSource.edited,
        dn: '40',
        dnOrigin: 'manual',
        userFluid: 'CW',
        flowMark: PidPipeFlowMark(.32, true, PidFlowSource.user)));
const bottom = PipeTrace(
    420,
    315,
    420,
    556,
    TraceInk.manual,
    PidInfo(
        tag: 'CW-01',
        route: 'W-733',
        source: PidSource.edited,
        dn: '40',
        dnOrigin: 'manual',
        userFluid: 'CW'));
const symbol = PipeTrace(
    397,
    315,
    443,
    315,
    TraceInk.symbol,
    PidInfo(
        kind: PidKind.valve,
        tag: 'V-72',
        evidence: portBox,
        source: PidSource.reviewed));
final portNote = PidNote('P', portBox);

Future<PidProject> seedPorts(LocalRecordOwner owner,
    {bool valve = false}) async {
  const id = 'QA-PORT-106';
  final pic = img.Image(width: 840, height: 630);
  final legend = img.Image(width: 630, height: 220);
  final ink = img.ColorRgb8(15, 35, 75);
  for (final p in [pic, legend]) {
    img.fill(p, color: img.ColorRgb8(252, 252, 250));
  }
  void line(int x, int y, int u, int v) =>
      img.drawLine(pic, x1: x, y1: y, x2: u, y2: v, color: ink, thickness: 4);
  line(74, 315, 766, 315);
  line(420, 315, 420, 556);
  line(280, 299, 309, 315);
  line(280, 331, 309, 315);
  for (final (x, y, tag) in [
    (84, 239, 'W-731'),
    (594, 239, 'W-732'),
    (458, 452, 'W-733'),
    (401, 264, 'P')
  ]) {
    img.drawString(pic, tag, font: img.arial48, x: x, y: y, color: ink);
  }
  for (final (y, msg) in [(15, 'CW = COOLING WATER'), (110, 'A = AIR')]) {
    img.drawString(legend, msg, font: img.arial48, x: 32, y: y, color: ink);
  }
  if (valve) {
    line(397, 301, 443, 329);
    line(397, 329, 443, 301);
    line(397, 301, 397, 329);
    line(443, 301, 443, 329);
  }
  final drawing = PidDrawing(
      840, 630, img.encodePng(pic), [west, east, bottom, if (valve) symbol]);
  final project = PidProject(id, 'CW-01 / H3', drawing, [portNote], 'image');
  await PidStore.put(project, owner);
  await PidStore.savePhoto(id, null, img.encodePng(legend), owner);
  return project;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(seedDrawings);
  test('a label cannot hide three pipe ends or imply their connection', () {
    for (final parts in [
      [west, east, bottom],
      [bottom, west, east]
    ]) {
      expect(markAt(portCenter, [portNote], parts, 8), isNull);
      expect(
          markAt(portCenter - const Offset(0, 20), [portNote], parts, 8)?.note,
          same(portNote));
    }
  });
  testWidgets('verification keeps the printed mark above the pipe end in frame',
      (t) async {
    final p = await seedPorts(await LocalRecordOwner.capture());
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: MaterialApp(
            home: PidPipeVerification(
                drawing: p.drawing,
                part: bottom,
                turns: 0,
                save: (_) async => false))));
    await t.pumpAndSettle();
    final preview = t.widget<PidConnectionMap>(find.byType(PidConnectionMap));
    expect(preview.frame.contains(portBox.topLeft), isTrue);
    expect(preview.frame.contains(const Offset(600, 490)), isTrue);
    expect(preview.strokes, [bottom]);
    expect(preview.arrows, isEmpty);
  });
  Future<List<Object>> open(WidgetTester t, int turns,
      {bool valve = false}) async {
    final project =
        await seedPorts(await LocalRecordOwner.capture(), valve: valve);
    final actions = <Object>[];
    t.view.physicalSize = const Size(390, 852);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: MaterialApp(
            home: Scaffold(
                body: ListView(children: [
          PidPhotoReader(
              drawing: project.drawing,
              notes: project.notes,
              parts: project.drawing.traces,
              turns: turns,
              onPart: actions.add,
              onNote: actions.add,
              onUnknown: actions.add)
        ])))));
    await t.pumpAndSettle();
    await cross(t);
    return actions;
  }

  for (final (turns, place) in [
    (0, 'right'),
    (1, 'below'),
    (2, 'left'),
    (3, 'above')
  ]) {
    testWidgets('a pipe under OCR can be inspected at turn $turns', (t) async {
      final opened = await open(t, turns);
      final target = branch('W-732');
      expect(target, findsOneWidget);
      expect(find.descendant(of: target, matching: find.byType(Image)),
          findsOneWidget);
      expect(
          find.descendant(
              of: target,
              matching: find.textContaining(
                  'Segment ${place == 'left' || place == 'right' ? 'on the ' : ''}$place')),
          findsOneWidget);
      expect(
          find.descendant(
              of: branch('W-733'),
              matching: find.textContaining('Check direction')),
          findsOneWidget);
      await t.ensureVisible(target);
      await t.tap(target);
      await t.pumpAndSettle();
      expect(find.text('Line · W-732'), findsOneWidget);
      expect(find.text('Line · W-731'), findsNothing);
      final details = find.text('Details');
      await t.ensureVisible(details);
      await t.pumpAndSettle();
      await t.tap(details);
      expect(opened.single, same(east));
    });
  }
  testWidgets(
      'a printed P remains separately selectable from a symbol and the pipes',
      (t) async {
    final opened = await open(t, 0, valve: true);
    expect(branch('V-72'), findsOneWidget);
    expect(branch('W-731'), findsOneWidget);
    final letter = branch('P');
    expect(find.text('Choose an item (5)'), findsOneWidget);
    expect(t.getTopLeft(branch('V-72')).dy, lessThan(t.getTopLeft(letter).dy));
    await t.ensureVisible(letter);
    await t.pumpAndSettle();
    await t.tap(letter);
    await t.pumpAndSettle();
    final details = find.text('Details');
    await t.ensureVisible(details);
    await t.pumpAndSettle();
    await t.tap(details);
    expect(opened.single, same(portNote));
  });
  testWidgets('a profile change dismisses the private endpoint comparison',
      (t) async {
    final opened = await open(t, 0);
    expect(branch('W-732'), findsOneWidget);
    await t.runAsync(() => AccountService.instance.signIn('other', 'fixture'));
    await t.pumpAndSettle();
    expect(branch('W-732'), findsNothing);
    expect(opened, isEmpty);
  });
}
