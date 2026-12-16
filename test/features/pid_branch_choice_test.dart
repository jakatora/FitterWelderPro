import 'package:cut_list_app/database/local_record_owner.dart';
import 'package:cut_list_app/features/pid_model/pid_info.dart';
import 'package:cut_list_app/features/pid_model/pid_model_page.dart';
import 'package:cut_list_app/features/pid_model/pid_photo_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_pipe_flow_mark.dart';
import 'package:cut_list_app/features/pid_model/pid_project.dart';
import 'package:cut_list_app/features/pid_model/pid_reader.dart';
import 'package:cut_list_app/features/pid_model/pid_sheet_backup.dart';
import 'package:cut_list_app/features/pid_model/pid_viewport.dart'
    show drawingRect;
import 'package:cut_list_app/i18n/app_language.dart';
import 'package:cut_list_app/services/account_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'pid_personal_title_test.dart' show seedDrawings, hit, keyOf;

const sheet = 'qa-branches';
const title = 'CW / H3';
const falling = PipeTrace(
    100,
    75,
    740,
    555,
    TraceInk.manual,
    PidInfo(
        tag: 'L-27',
        route: 'CW-731',
        source: PidSource.edited,
        dn: '40',
        dnOrigin: 'manual',
        userFluid: 'CW',
        flowMark: PidPipeFlowMark(.74, true, PidFlowSource.user)));
const rising = PipeTrace(
    100,
    555,
    740,
    75,
    TraceInk.manual,
    PidInfo(
        tag: 'L-27',
        route: 'CW-732',
        source: PidSource.edited,
        dn: '40',
        dnOrigin: 'manual',
        userFluid: 'CW',
        flowMark: PidPipeFlowMark(.8, true, PidFlowSource.drawing)));
const side = PipeTrace(
    420,
    315,
    802,
    315,
    TraceInk.manual,
    PidInfo(
        route: 'L-03',
        localRoute: true,
        source: PidSource.edited,
        flowMark: PidPipeFlowMark(.6, true, PidFlowSource.suggestion)));

Future<PidProject> seedBranches(LocalRecordOwner owner,
    {bool labels = true}) async {
  final pic = img.Image(width: 840, height: 630);
  final legend = img.Image(width: 600, height: 240);
  final ink = img.ColorRgb8(19, 54, 94);
  for (final i in [pic, legend]) {
    img.fill(i, color: img.ColorRgb8(255, 255, 255));
  }
  void draw(int x, int y, int u, int v) =>
      img.drawLine(pic, x1: x, y1: y, x2: u, y2: v, color: ink, thickness: 5);
  for (final p in [falling, rising, side]) {
    draw(p.x1.round(), p.y1.round(), p.x2.round(), p.y2.round());
    final f = p.info.flowMark!;
    if (!f.visible) continue;
    final a = Offset(p.x1, p.y1),
        b = Offset(p.x2, p.y2),
        d = f.axis(a, b),
        tip = f.position(a, b);
    for (final n in [-14, 14]) {
      final end = tip - d * 32 + Offset(-d.dy, d.dx) * n.toDouble();
      draw(tip.dx.round(), tip.dy.round(), end.dx.round(), end.dy.round());
    }
  }
  for (final (y, name) in [(56, '731'), (520, '732')]) {
    img.drawString(pic, 'CW-$name DN40',
        font: img.arial48, x: 216, y: y, color: ink);
  }
  for (final (y, name) in [(30, 'CW = COOLING WATER'), (120, 'A = AIR')]) {
    img.drawString(legend, name, font: img.arial48, x: 24, y: y, color: ink);
  }
  final drawing =
      PidDrawing(840, 630, img.encodePng(pic), const [falling, rising, side]);
  final p = PidProject(
      sheet,
      title,
      drawing,
      [
        if (labels) ...[
          PidNote('CW-731 DN40', const Rect.fromLTWH(216, 56, 345, 52)),
          PidNote('CW-732 DN40', const Rect.fromLTWH(216, 520, 345, 52)),
        ]
      ],
      'image');
  await PidStore.put(p, owner);
  await PidStore.savePhoto(sheet, null, img.encodePng(legend), owner);
  return p;
}

Future<void> cross(WidgetTester t) async {
  final viewer = find.byType(InteractiveViewer).first;
  await Scrollable.ensureVisible(t.element(viewer), alignment: .5);
  await t.pumpAndSettle();
  await t.tapAt(t.getCenter(viewer));
  await t.pumpAndSettle();
}

Finder branch(String label) => find.widgetWithText(ListTile, label);

void expectClearBadge(WidgetTester t) {
  final view = find.byType(InteractiveViewer).first;
  final viewport = t.getRect(view);
  final box = t.renderObject<RenderBox>(
      find.descendant(of: view, matching: find.byType(Image)).first);
  final p = t.widget<PidPhotoReader>(find.byType(PidPhotoReader));
  final rect = drawingRect(box.size, p.drawing);
  final label = find.textContaining('· DN 40');
  if (p.notes.isEmpty) expect(label, findsNothing);
  if (label.evaluate().isEmpty) return;
  final badge = t.getRect(label.first).inflate(5);
  for (final note in p.notes) {
    Offset onPage(Offset xy) =>
        box.localToGlobal(rect.topLeft + xy * (rect.width / 840));
    final region =
        Rect.fromPoints(onPage(note.box.topLeft), onPage(note.box.bottomRight));
    if (viewport.overlaps(badge)) expect(badge.overlaps(region), isFalse);
  }
  for (final pipe in [falling, rising]) {
    for (int i = 0; i < 200; i++) {
      final xy = Offset.lerp(
          Offset(pipe.x1, pipe.y1), Offset(pipe.x2, pipe.y2), i / 200)!;
      final point = box.localToGlobal(rect.topLeft + xy * (rect.width / 840));
      if (viewport.contains(point)) {
        expect(badge.contains(point), isFalse,
            reason: '$point on ${pipe.info.route} overlaps $badge');
      }
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(seedDrawings);
  Future<PidProject> open(WidgetTester t, int turns) async {
    final p = await seedBranches(await LocalRecordOwner.capture());
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 850);
    addTearDown(t.view.reset);
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.en),
        child: MaterialApp(
            home: Scaffold(
                body: ListView(children: [
          PidPhotoReader(
              drawing: p.drawing,
              notes: p.notes,
              parts: p.drawing.traces,
              turns: turns,
              onPart: (_) {},
              onNote: (_) {},
              onUnknown: (_) {})
        ])))));
    await t.pumpAndSettle();
    await cross(t);
    return p;
  }

  for (final turns in [0, 1, 2, 3]) {
    testWidgets(
        'distinguish diagonal lines and keep the selected tip in view at $turns',
        (t) async {
      final p = await open(t, turns);
      final dir = [
        'up and right',
        'down and right',
        'down and left',
        'up and left'
      ][turns];
      final other = [
        'down and right',
        'down and left',
        'up and left',
        'up and right'
      ][turns];
      for (final (name, expected) in [
        ('CW-731', other),
        ('CW-732', dir),
        ('app ID L-03', 'Check direction')
      ]) {
        final row = branch(name);
        expect(row, findsOneWidget);
        expect(
            find.descendant(of: row, matching: find.textContaining(expected)),
            findsOneWidget);
        final thumb = t.widget<Image>(
            find.descendant(of: row, matching: find.byType(Image)));
        expect(
            (thumb.image as MemoryImage).bytes, same(p.drawing.displayImage));
      }
      final unconfirmed = branch('app ID L-03');
      expect(
          find.descendant(
              of: unconfirmed, matching: find.textContaining('Arrow')),
          findsNothing);
      expect(
          find.descendant(
              of: branch('CW-731'),
              matching: find.textContaining('user entry')),
          findsOneWidget);
      expect(
          find.descendant(
              of: branch('CW-732'),
              matching: find.textContaining('user entry')),
          findsNothing);
      await hit(t, branch('CW-732'));
      expectClearBadge(t);
      expect(find.text('Line · CW-732'), findsOneWidget);
      expect(find.textContaining('CW-731'), findsNothing);
      expect(find.text('Direction on sheet · $dir'), findsOneWidget);
      final view = find.byType(InteractiveViewer);
      final box = t.renderObject<RenderBox>(
          find.descendant(of: view, matching: find.byType(Image)).first);
      final rect = drawingRect(box.size, p.drawing);
      for (final xy in [const Offset(420, 315), const Offset(612, 171)]) {
        final pos = box.localToGlobal(rect.topLeft + xy * (rect.width / 840));
        expect(t.getRect(view).deflate(4).contains(pos), isTrue,
            reason: '$xy at $pos');
      }
    });
  }
  testWidgets(
      'cancel and select the unconfirmed branch without adopting its suggestion',
      (t) async {
    await open(t, 2);
    await hit(t, find.text('Cancel'));
    expect(find.textContaining('Direction on sheet'), findsNothing);
    await cross(t);
    await hit(t, branch('app ID L-03'));
    expect(find.textContaining('Direction on sheet'), findsNothing);
    expect(find.text('Line · app ID L-03'), findsOneWidget);
    expect(find.textContaining('Check the flow direction'), findsOneWidget);
  });

  testWidgets('account change removes every branch preview', (t) async {
    await open(t, 1);
    expect(find.byType(ListTile), findsNWidgets(3));
    await t.runAsync(() => AccountService.instance.signIn('B', 'test'));
    await t.pumpAndSettle();
    expect(find.byType(ListTile), findsNothing);
    expect(find.textContaining('CW-732'), findsNothing);
  });
  testWidgets('reopen ZIP, compare separate legend, verify only one branch',
      (t) async {
    final owner = await LocalRecordOwner.capture();
    final p = await seedBranches(owner);
    final legend = (await PidStore.photo(sheet, null, owner))!;
    final backup = await PidSheetBackup.capture(sheet, owner);
    final copy = PidSheetBackup.decode(backup.encode(), owner);
    await (await PidStore.db(owner))
        .delete('drawings', where: 'id=?', whereArgs: [sheet]);
    await expectLater(copy.restore(), throwsA(isA<PidSheetExists>()));
    await (await PidStore.db(owner))
        .delete('detail_photos', where: 'drawing=?', whereArgs: [sheet]);
    await copy.restore();
    final restored = await PidStore.photo(sheet, null, owner);
    expect(restored!.$1, legend.$1);
    expect(restored.$1, isNot(p.drawing.preview));
    await t.pumpWidget(AppLanguageScope(
        controller: AppLanguageController(AppLanguage.pl),
        child: const MaterialApp(home: PidModelPage())));
    await t.pumpAndSettle();
    await hit(t, find.text(title));
    await cross(t);
    await hit(t, branch('CW-732'));
    await hit(t, keyOf('pid-reader-verify'));
    await t.enterText(keyOf('pipe-check-code'), 'A');
    await hit(t, keyOf('pipe-check-legend'));
    expect(
        find.descendant(
            of: find.byType(AppBar), matching: find.text('Legenda')),
        findsOneWidget);
    final shown = t
        .widgetList<Image>(find.byType(Image))
        .map((w) => w.image)
        .whereType<MemoryImage>();
    expect(shown.last.bytes, orderedEquals(legend.$1));
    await hit(t, find.byType(CloseButton).last);
    await hit(t, keyOf('pipe-check-save'));
    final saved = (await PidStore.get(sheet, owner))!;
    expect(saved.drawing.preview, p.drawing.preview);
    expect(saved.drawing.traces.first.toJson(), falling.toJson());
    final checked = saved.drawing.traces[1].info;
    expect(checked.pipeFluidCode, 'A');
    expect(checked.flowMark!.json(), rising.info.flowMark!.json());
    expect((await PidStore.photo(sheet, null, owner))!.$1, legend.$1);
  });
}
